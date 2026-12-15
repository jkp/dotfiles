"""The merge-gate verdict table in coord's shared Dolt database, reached through `bd sql`.

Records are append-only. One record can exceed a command-line argument, so it is
stored as chunk rows sharing an entry id. The final chunk completes the record and
takes the repository's next sequence number, so precedence follows commit order.
"""

import functools
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import uuid

REPO = re.compile(r"[A-Za-z0-9_-]+/[A-Za-z0-9_-][A-Za-z0-9_.-]*")
ENTRY = re.compile(r"[0-9a-f]{32}")
TABLE = "merge_gate_verdicts"
# Hex doubles each chunk inside the query, which must stay under Linux's 128 KiB per-argument limit.
CHUNK_BYTES = 48 * 1024
BD_TIMEOUT = 30
SEQ_ATTEMPTS = 8
# Dolt refuses a commit whose rows collide on (repo, seq) with a concurrent writer's.
SEQ_CONFLICT = re.compile(r"constraint violation|duplicate entry|deadlock|serializ|try restarting", re.IGNORECASE)
# The `bd sql` errors (bd 1.3.4, cmd/bd/sql.go) that prove the statement wrote nothing: the server's own refusal,
# with its MySQL code, or one of bd's failures before the statement reaches the server.
REFUSAL = re.compile(
    r"(?:exec|query) error: Error \d+ \([0-9A-Z]{5}\): .+"
    r"|no database connection available \(.*\)"
    r"|storage backend does not support raw DB access"
    r"|underlying database not available",
    re.DOTALL,
)
# The caller's bd settings could point bd at another database; credentials cannot (as coord does).
KEPT_BD_VARS = {"BEADS_DOLT_PASSWORD", "BEADS_CREDENTIALS_FILE", "BEADS_DOLT_CREDENTIAL_COMMAND"}


class StoreError(Exception):
    def __str__(self):
        # One line within 1000 bytes, so it fits coord's 1536-byte stdout cap with the tools' own wording.
        return " ".join(super().__str__().split()).encode("utf-8")[:1000].decode("utf-8", "ignore")


class NotRun(StoreError):
    """bd never started, so the statement certainly did not run."""


class Refused(StoreError):
    """bd or the server answered with an error, so the statement certainly wrote nothing."""


class Conflict(StoreError):
    """Rows under an entry id hold something other than the text being written."""


class OutcomeUnknown(StoreError):
    """A final chunk may or may not have committed, and reading it back failed too."""


def repo_name(repo):
    if not REPO.fullmatch(repo):
        raise StoreError(f"--repo must be in owner/name form, not {repo!r}")
    return repo.lower()


@functools.lru_cache(maxsize=None)
def beads_dir():
    """The physical .beads directory of the registry workspace, rendered from the same chezmoi
    data as coord's config.

    Resolved once per process, so one invocation never spans two stores, even if the file
    changes or a symlink in the path, the .beads link included, is retargeted mid-write.
    """
    xdg = os.environ.get("XDG_CONFIG_HOME", "")
    path = (Path(xdg) if os.path.isabs(xdg) else Path.home() / ".config") / "jamie-merge-gate/beads-dir"
    try:
        # Bytes, so universal newlines cannot hide a CR.
        content = path.read_bytes().decode("utf-8")
    except (OSError, UnicodeError) as exc:
        raise StoreError(f"cannot read the tracker file {path}: {exc}") from exc
    directory = content[:-1] if content.endswith("\n") else content
    rest = directory[2:] if directory.startswith("~/") else directory[1:] if directory.startswith("/") else None
    # coord and this checker resolve "~//x", "." and ".." differently, so allow only plain segments.
    segments = (rest or "").split("/")
    if (
        rest is None or not rest
        or not directory.isprintable()
        or any(segment in ("", ".", "..") for segment in segments[:-1]) or segments[-1] in (".", "..")
    ):
        raise StoreError(f"tracker file {path} must hold one plain absolute or ~/ path, not {directory!r}")
    workspace = os.path.realpath(Path.home() / rest if directory.startswith("~/") else directory)
    beads = os.path.realpath(os.path.join(workspace, ".beads"))
    # bd's workspace marker. bd is bound to this .beads through BEADS_DIR, which it treats as exact.
    if not os.path.isfile(os.path.join(beads, "metadata.json")):
        raise StoreError(f"tracker file {path} names {workspace}, which has no .beads/metadata.json")
    return beads


def text(value):
    """A SQL string literal that no content can escape."""
    return f"CONVERT(X'{value.encode('utf-8').hex()}' USING utf8mb4)"


def flag(value):
    return "TRUE" if value else "FALSE"


def sql(query, readonly=False):
    """Runs one statement with `bd sql --json` and returns its parsed output.

    `readonly` adds bd's --readonly, which also skips bd's startup maintenance and
    version-marker writes, so a reader can be killed at any point.
    """
    env = {
        key: value for key, value in os.environ.items()
        if not key.startswith(("BEADS_", "BD_")) or key in KEPT_BD_VARS
    }
    env["BD_NON_INTERACTIVE"] = "1"
    # bd would otherwise queue usage events and touch its flush marker under ~/.beads.
    env["BD_DISABLE_METRICS"] = "1"
    env["BD_DISABLE_EVENT_FLUSH"] = "1"
    # Exact selection: unlike -C, an explicit BEADS_DIR never walks up to a parent workspace.
    env["BEADS_DIR"] = beads_dir()
    argv = ["bd", "--actor", "jamie-merge-gate", *(["--readonly"] if readonly else []), "--json", "sql", query]
    try:
        done = subprocess.run(
            argv, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=BD_TIMEOUT,
        )
    except FileNotFoundError as exc:
        raise NotRun(f"bd is not installed or not on PATH: {exc}") from exc
    except subprocess.TimeoutExpired as exc:
        raise StoreError(f"bd sql timed out after {BD_TIMEOUT}s") from exc
    except OSError as exc:
        raise NotRun(f"cannot run bd: {exc}") from exc
    try:
        result = json.loads(done.stdout.decode("utf-8"))
    except (UnicodeError, ValueError):
        result = None
    if isinstance(result, dict) and "error" in result:
        message = result["error"]
        # Only a recognised refusal with a failing exit proves nothing was written. Anything else (a dropped
        # connection, an unknown or empty message, an error with exit 0) leaves the statement's fate open.
        definite = done.returncode != 0 and isinstance(message, str) and REFUSAL.fullmatch(message)
        raise (Refused if definite else StoreError)(f"bd sql failed: {message}")
    if done.returncode != 0:
        lines = [line.strip() for line in done.stderr.decode("utf-8", "replace").splitlines() if line.strip()]
        # As coord does: bd's "Error" line explains the failure; warnings come before it and hints after.
        error = next((line for line in lines if line.startswith("Error")), None)
        raise StoreError(error or " | ".join(lines[-3:]) or f"bd sql exited with status {done.returncode}")
    if result is None:
        raise StoreError("bd sql printed output that is not JSON")
    return result


def write(query):
    """Runs a statement that returns no rows; returns the rows it affected, if bd reports them."""
    result = sql(query)
    if not isinstance(result, dict):
        raise StoreError(f"unexpected bd sql write result: {str(result)[:200]}")
    count = result.get("rows_affected")
    return count if type(count) is int else None


def rows(query, readonly=False):
    result = sql(query, readonly)
    if not isinstance(result, list) or not all(isinstance(row, dict) for row in result):
        raise StoreError(f"unexpected bd sql query result: {str(result)[:200]}")
    return result


def chunks(data):
    """Splits UTF-8 bytes at line boundaries, or at character boundaries inside a long line."""
    out, current = [], b""
    for line in data.splitlines(keepends=True):
        if current and len(current) + len(line) > CHUNK_BYTES:
            out.append(current)
            current = b""
        while len(line) > CHUNK_BYTES:
            cut = CHUNK_BYTES
            while line[cut] & 0xC0 == 0x80:
                cut -= 1
            if current:
                out.append(current)
                current = b""
            out.append(line[:cut])
            line = line[cut:]
        current += line
    if current:
        out.append(current)
    return out


def record(repo, entry_text, legacy=False):
    """Appends one record; returns its entry id and chunk count, or a count of 0 if a legacy import already exists."""
    repo = repo_name(repo)
    entry = uuid.uuid4().hex
    if legacy:
        # A replayed import must not become a newer record that outranks later ones.
        entry = hashlib.sha256(repo.encode() + b"\0" + entry_text.encode("utf-8")).hexdigest()[:32]
    parts = chunks(entry_text.encode("utf-8"))
    # Also proves the tracker and the store work before any write, so a failure here is plainly "not written".
    # Chunks left by an interrupted import of the same text are identical, so keep them.
    present = entry_chunks(entry, repo, legacy, parts)
    if legacy and complete(present, len(parts)):
        return entry, 0
    host = socket.gethostname().split(".")[0]
    columns = f"INSERT INTO {TABLE} (repo, entry, chunk, last, seq, legacy, recorded_host, body)"
    try:
        for index, part in enumerate(parts[:-1]):
            if index in present:
                continue
            values = f"{text(repo)}, {text(entry)}, {index}, FALSE, NULL, {flag(legacy)}, {text(host)}, {text(part.decode('utf-8'))}"
            if write(f"{columns} VALUES ({values})") != 1:
                raise StoreError(f"chunk {index} of entry {entry} was not inserted")
    except StoreError as exc:
        # Another importer of the same file may have won the race.
        if legacy and complete(entry_chunks(entry, repo, legacy, parts), len(parts)):
            return entry, 0
        if legacy and "duplicate" in str(exc).lower():
            raise StoreError(f"an identical legacy import is in progress; rerun once it finishes ({exc})") from exc
        raise
    final = (
        f"{columns} SELECT {text(repo)}, {text(entry)}, {len(parts) - 1}, TRUE, COALESCE(MAX(seq), 0) + 1, "
        f"{flag(legacy)}, {text(host)}, {text(parts[-1].decode('utf-8'))} FROM {TABLE} WHERE repo = {text(repo)}"
    )
    for attempt in range(SEQ_ATTEMPTS):
        try:
            receipt = sql(final)
        except NotRun:
            raise
        except Refused as exc:
            # Nothing of ours was written. A legacy import may have lost to an identical concurrent one.
            if legacy and complete(entry_chunks(entry, repo, legacy, parts), len(parts)):
                return entry, 0
            if attempt + 1 == SEQ_ATTEMPTS or not SEQ_CONFLICT.search(str(exc)):
                raise
            continue
        except StoreError as exc:
            problem = str(exc)
        else:
            count = receipt.get("rows_affected") if isinstance(receipt, dict) else None
            if type(count) is int and count == 1:
                return entry, len(parts)
            problem = f"unexpected receipt {str(receipt)[:200]}"
        # The statement may have committed, or may still: read the entry back and never retry blind.
        unknown = f"outcome unknown for entry {entry}: check before re-recording; never re-record an older verdict over a newer one"
        try:
            seen = entry_chunks(entry, repo, legacy, parts)
        except Conflict:
            raise
        except StoreError as lookup:
            raise OutcomeUnknown(f"{unknown} (write: {problem}; read-back: {lookup})") from lookup
        if complete(seen, len(parts)):
            # Ours, or for a legacy import possibly an identical concurrent one.
            return entry, 0 if legacy else len(parts)
        raise OutcomeUnknown(f"{unknown} (write: {problem}; read-back found no complete record)")
    raise AssertionError("unreachable: the last attempt returns or raises")


def entry_chunks(entry, repo, legacy, parts):
    """Chunk number -> (final flag, seq) for the rows under one entry id, which must all hold this text.

    Malformed rows raise StoreError. Rows for another repo, the other kind of record, or other bytes raise
    Conflict, so a foreign or forged row can never pass for this write or import.
    """
    found = {}
    columns = ("chunk", "last", "seq", "repo", "legacy", "body")
    for row in rows(f"SELECT {', '.join(columns)} FROM {TABLE} WHERE entry = {text(entry)}"):
        chunk, seq = row.get("chunk"), row.get("seq")
        # Exact types: True and 1.0 would otherwise pass for chunk 1.
        if (
            not all(key in row for key in columns)
            or type(chunk) is not int or chunk < 0 or chunk in found
            or not (seq is None or type(seq) is int)
            or not isinstance(row["repo"], str) or not isinstance(row["body"], str)
        ):
            raise StoreError(f"malformed rows for entry {entry}: {str(row)[:200]}")
        last, row_legacy = flag_value(row, "last"), flag_value(row, "legacy")
        if chunk >= len(parts) or row["repo"] != repo or row_legacy != legacy or row["body"] != parts[chunk].decode("utf-8"):
            raise Conflict(
                f"conflicting rows for entry {entry}: chunk {chunk} does not hold this "
                f"{'import' if legacy else 'record'} for {repo}"
            )
        found[chunk] = (last, seq)
    return found


def complete(found, count):
    """Whether entry_chunks found exactly chunks 0..count-1, with only the last final and carrying a seq."""
    final = count - 1
    return set(found) == set(range(count)) and all(
        (last and seq is not None and seq >= 1) if chunk == final else (not last and seq is None)
        for chunk, (last, seq) in found.items()
    )


def flag_value(row, key):
    value = row.get(key)
    if value is True or value is False or (type(value) is int and value in (0, 1)):
        return bool(value)
    raise StoreError(f"unexpected {key} in verdict row {str(row)[:200]}")


def read(repo):
    """The text of every complete record, highest precedence first: live records by
    descending sequence, then legacy imports by descending sequence."""
    entries = {}
    columns = ("entry", "chunk", "last", "seq", "legacy", "body")
    for row in rows(f"SELECT {', '.join(columns)} FROM {TABLE} WHERE repo = {text(repo_name(repo))} ORDER BY id", readonly=True):
        if not all(column in row for column in columns):
            raise StoreError(f"malformed verdict row (missing a column): {str(row)[:200]}")
        entry, chunk, seq, body = row["entry"], row["chunk"], row["seq"], row["body"]
        last, legacy = flag_value(row, "last"), flag_value(row, "legacy")
        if (
            not isinstance(entry, str) or not ENTRY.fullmatch(entry)
            or type(chunk) is not int or chunk < 0
            or not isinstance(body, str)
            or (seq is not None if not last else type(seq) is not int or seq < 1)
        ):
            raise StoreError(f"malformed verdict row: {str(row)[:200]}")
        parts = entries.setdefault(entry, {})
        if chunk in parts:
            raise StoreError(f"corrupt verdict record {entry} for {repo}: duplicate chunk {chunk}")
        if not body:
            # Writers never store an empty chunk; one would hide the record it belongs to.
            raise StoreError(f"corrupt verdict record {entry} for {repo}: empty chunk {chunk}")
        parts[chunk] = (last, seq, legacy, body)
    records, seqs = [], {}
    for entry, parts in entries.items():
        n = len(parts)
        # A writer that died mid-record leaves no final chunk: skip it. Anything else malformed is corruption.
        if not any(part[0] for part in parts.values()):
            continue
        if set(parts) != set(range(n)) or [parts[i][0] for i in range(n)] != [False] * (n - 1) + [True]:
            raise StoreError(f"corrupt verdict record {entry} for {repo}: final chunk without exactly chunks 0..{n - 1}")
        if len({parts[i][2] for i in range(n)}) != 1:
            raise StoreError(f"corrupt verdict record {entry} for {repo}: mixes legacy and live chunks")
        _, seq, legacy, _ = parts[n - 1]
        if seq in seqs:
            raise StoreError(f"corrupt verdict records {seqs[seq]} and {entry} for {repo}: both have seq {seq}")
        seqs[seq] = entry
        body = "".join(parts[i][3] for i in range(n))
        if not body.strip():
            raise StoreError(f"corrupt verdict record {entry} for {repo}: blank body")
        records.append((not legacy, seq, body))
    return [body for _, _, body in sorted(records, key=lambda item: item[:2], reverse=True)]


def init():
    """Creates the table and its append-only triggers if absent."""
    write(
        f"CREATE TABLE IF NOT EXISTS {TABLE} ("
        "id BIGINT AUTO_INCREMENT PRIMARY KEY, "
        "repo VARCHAR(255) NOT NULL, "
        "entry CHAR(32) NOT NULL, "
        "chunk INT NOT NULL, "
        "last BOOLEAN NOT NULL, "
        "seq BIGINT NULL, "
        "legacy BOOLEAN NOT NULL, "
        "recorded_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6), "
        "recorded_host VARCHAR(255) NOT NULL, "
        "body LONGTEXT NOT NULL, "
        "UNIQUE KEY entry_chunk (entry, chunk), "
        "UNIQUE KEY repo_seq (repo, seq), "
        "KEY repo_id (repo, id), "
        "CHECK (last IN (0, 1)), "
        "CHECK (legacy IN (0, 1)), "
        "CHECK (chunk >= 0), "
        "CHECK ((last = 1 AND seq IS NOT NULL AND seq >= 1) OR (last = 0 AND seq IS NULL)), "
        "CHECK (CHAR_LENGTH(body) > 0))"
    )
    existing = {
        str(row.get("TRIGGER_NAME")) for row in rows(
            "SELECT TRIGGER_NAME FROM information_schema.TRIGGERS "
            f"WHERE TRIGGER_SCHEMA = DATABASE() AND EVENT_OBJECT_TABLE = '{TABLE}'"
        )
    }
    for event in ("UPDATE", "DELETE"):
        name = f"{TABLE}_no_{event.lower()}"
        if name not in existing:
            # Dolt accepts SIGNAL in a trigger only inside BEGIN ... END.
            write(
                f"CREATE TRIGGER {name} BEFORE {event} ON {TABLE} FOR EACH ROW BEGIN "
                f"SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '{TABLE} is append-only'; END"
            )
