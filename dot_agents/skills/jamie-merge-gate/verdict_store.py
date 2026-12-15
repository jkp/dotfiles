"""The merge-gate verdict table in coord's shared Dolt database, reached through `bd sql`.

Records are append-only. One record can exceed a command-line argument, so it is
stored as chunk rows sharing an entry id. The final chunk completes the record and
takes the repository's next sequence number, so precedence follows commit order.
"""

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
# The single-line TOML values config.toml.tmpl renders: a plain string, an integer, a boolean, or an array of strings.
CONFIG_STRING = r'"[^"\\]*"'
CONFIG_VALUE = (
    rf'(?P<value>{CONFIG_STRING}|-?[0-9]+|true|false'
    rf'|\[[ \t]*(?:{CONFIG_STRING}(?:[ \t]*,[ \t]*{CONFIG_STRING})*[ \t]*,?[ \t]*)?\])'
)
# The caller's bd settings could point bd at another database; credentials cannot (as coord does).
KEPT_BD_VARS = {"BEADS_DOLT_PASSWORD", "BEADS_CREDENTIALS_FILE", "BEADS_DOLT_CREDENTIAL_COMMAND"}


class StoreError(Exception):
    def __str__(self):
        # One bounded line: coord keeps only the start of the checker's stdout.
        return " ".join(super().__str__().split())[:1000]


def repo_name(repo):
    if not REPO.fullmatch(repo):
        raise StoreError(f"--repo must be in owner/name form, not {repo!r}")
    return repo.lower()


def beads_dir():
    """The registry workspace from coord's own config, so both always use the same database."""
    path = Path(os.environ.get("COORD_CONFIG") or Path.home() / ".config/coord/config.toml")
    try:
        content = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        raise StoreError(f"cannot read coord config {path}: {exc}") from exc
    # No tomllib on macOS's Python 3.9: accept only the simple shape config.toml.tmpl renders.
    if '"""' in content or "'''" in content:
        raise StoreError(f"coord config {path} has a multiline string; expected the rendered shape")
    # Every line is blank, a comment, a unique [bare.table] header, or bare_key = <one complete value>.
    section, found, tables, keys = None, [], set(), set()
    for line in content.splitlines():
        header = re.fullmatch(r"\[([A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*)\][ \t]*(?:#.*)?", line)
        key = re.fullmatch(rf"[ \t]*([A-Za-z0-9_-]+)[ \t]*=[ \t]*{CONFIG_VALUE}[ \t]*(?:#.*)?", line)
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if header:
            if header[1] in tables:
                raise StoreError(f"coord config {path} repeats the table [{header[1]}]")
            section = header[1]
            tables.add(section)
        elif not key:
            raise StoreError(f"coord config {path} has a line outside the rendered shape: {line.strip()}")
        elif (section, key[1]) in keys:
            raise StoreError(f"coord config {path} repeats {key[1]} in [{section}]")
        else:
            keys.add((section, key[1]))
            if key[1] == "beads_dir":
                if section != "registry" or not re.fullmatch(CONFIG_STRING, key["value"]):
                    raise StoreError(f"coord config {path} has an unexpected beads_dir line: {line.strip()}")
                found.append(key["value"][1:-1])
    if len(found) != 1:
        raise StoreError(f"coord config {path} must set [registry] beads_dir exactly once")
    directory = found[0]
    rest = directory[2:] if directory.startswith("~/") else directory[1:] if directory.startswith("/") else None
    # coord and this checker resolve "~//x", "." and ".." differently, so allow only plain segments.
    segments = (rest or "").split("/")
    if rest is None or not rest or any(segment in ("", ".", "..") for segment in segments[:-1]) or segments[-1] in (".", ".."):
        raise StoreError(f"coord config {path} beads_dir must be a plain absolute or ~/ path, not {directory!r}")
    return str(Path.home() / rest) if directory.startswith("~/") else directory


def text(value):
    """A SQL string literal that no content can escape."""
    return f"CONVERT(X'{value.encode('utf-8').hex()}' USING utf8mb4)"


def flag(value):
    return "TRUE" if value else "FALSE"


def sql(query):
    """Runs one statement with `bd sql --json` and returns its parsed output."""
    env = {
        key: value for key, value in os.environ.items()
        if not key.startswith(("BEADS_", "BD_")) or key in KEPT_BD_VARS
    }
    env["BD_NON_INTERACTIVE"] = "1"
    argv = ["bd", "-C", beads_dir(), "--actor", "jamie-merge-gate", "--json", "sql", query]
    try:
        done = subprocess.run(
            argv, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=BD_TIMEOUT,
        )
    except FileNotFoundError as exc:
        raise StoreError(f"bd is not installed or not on PATH: {exc}") from exc
    except subprocess.TimeoutExpired as exc:
        raise StoreError(f"bd sql timed out after {BD_TIMEOUT}s") from exc
    except OSError as exc:
        raise StoreError(f"cannot run bd: {exc}") from exc
    try:
        result = json.loads(done.stdout.decode("utf-8"))
    except (UnicodeError, ValueError):
        result = None
    if isinstance(result, dict) and "error" in result:
        raise StoreError(f"bd sql failed: {result['error']}")
    if done.returncode != 0:
        lines = [line.strip() for line in done.stderr.decode("utf-8", "replace").splitlines() if line.strip()]
        raise StoreError(lines[0] if lines else f"bd sql exited with status {done.returncode}")
    if result is None:
        raise StoreError("bd sql printed output that is not JSON")
    return result


def write(query):
    """Runs a statement that returns no rows; returns the rows it affected, if bd reports them."""
    result = sql(query)
    if not isinstance(result, dict):
        raise StoreError(f"unexpected bd sql write result: {str(result)[:200]}")
    return result.get("rows_affected")


def rows(query):
    result = sql(query)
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
    entry, present = uuid.uuid4().hex, {}
    if legacy:
        # A replayed import must not become a newer record that outranks later ones.
        entry = hashlib.sha256(repo.encode() + b"\0" + entry_text.encode("utf-8")).hexdigest()[:32]
        # Chunks left by an interrupted import of the same text are identical, so keep them.
        present = imported_chunks(entry)
        if imported(present):
            return entry, 0
    host = socket.gethostname().split(".")[0]
    parts = chunks(entry_text.encode("utf-8"))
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
        if legacy and imported(imported_chunks(entry)):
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
            inserted = write(final)
            break
        except StoreError as exc:
            if legacy and imported(imported_chunks(entry)):
                return entry, 0
            if attempt + 1 == SEQ_ATTEMPTS or not SEQ_CONFLICT.search(str(exc)):
                raise
    if inserted != 1:
        raise StoreError(f"the final chunk of entry {entry} was not inserted")
    return entry, len(parts)


def imported_chunks(entry):
    """Chunk number -> final flag for the rows of one entry."""
    return {row.get("chunk"): flag_value(row, "last") for row in rows(f"SELECT chunk, last FROM {TABLE} WHERE entry = {text(entry)}")}


def imported(chunks_seen):
    n = len(chunks_seen)
    return n > 0 and set(chunks_seen) == set(range(n)) and [chunks_seen[i] for i in range(n)] == [False] * (n - 1) + [True]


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
    for row in rows(f"SELECT {', '.join(columns)} FROM {TABLE} WHERE repo = {text(repo_name(repo))} ORDER BY id"):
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
        parts[chunk] = (last, seq, legacy, body)
    complete, seqs = [], {}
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
        complete.append((not legacy, seq, "".join(parts[i][3] for i in range(n))))
    return [body for _, _, body in sorted(complete, key=lambda item: item[:2], reverse=True)]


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
        "CHECK ((last = 1 AND seq IS NOT NULL AND seq >= 1) OR (last = 0 AND seq IS NULL)))"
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
