"""The merge-gate verdict table in coord's shared Dolt database, reached through `bd sql`.

Entries are append-only. One entry can exceed a command-line argument, so it is
stored as chunk rows sharing an entry id; the last chunk marks it complete.
"""

import json
import os
from pathlib import Path
import re
import socket
import subprocess
import uuid

REPO = re.compile(r"[A-Za-z0-9_-]+/[A-Za-z0-9_-][A-Za-z0-9_.-]*")
TABLE = "merge_gate_verdicts"
# Hex doubles each chunk inside the query, which must stay under Linux's 128 KiB per-argument limit.
CHUNK_BYTES = 48 * 1024
BD_TIMEOUT = 30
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
        lines = path.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeError) as exc:
        raise StoreError(f"cannot read coord config {path}: {exc}") from exc
    section = None
    for line in lines:
        # No tomllib on macOS's Python 3.9: read the shape config.toml.tmpl renders.
        header = re.fullmatch(r"\s*\[([^\]]+)\]\s*(?:#.*)?", line)
        if header:
            section = header[1].strip()
            continue
        value = re.fullmatch(r"""\s*beads_dir\s*=\s*("(?:[^"\\]|\\.)*"|'[^']*')\s*(?:#.*)?""", line)
        if section == "registry" and value:
            raw = value[1]
            directory = json.loads(raw) if raw.startswith('"') else raw[1:-1]
            if directory.startswith("~/"):
                directory = str(Path.home() / directory[2:])
            return directory
    raise StoreError(f"coord config {path} has no [registry] beads_dir")


def text(value):
    """A SQL string literal that no content can escape."""
    return f"CONVERT(X'{value.encode('utf-8').hex()}' USING utf8mb4)"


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


def record(repo, entry_text):
    """Appends one entry; returns its id and chunk count."""
    repo = repo_name(repo)
    entry = uuid.uuid4().hex
    host = socket.gethostname().split(".")[0]
    parts = chunks(entry_text.encode("utf-8"))
    for index, part in enumerate(parts):
        inserted = write(
            f"INSERT INTO {TABLE} (repo, entry, chunk, last, recorded_host, body) VALUES "
            f"({text(repo)}, {text(entry)}, {index}, {'TRUE' if index == len(parts) - 1 else 'FALSE'}, "
            f"{text(host)}, {text(part.decode('utf-8'))})"
        )
        if inserted != 1:
            raise StoreError(f"chunk {index} of entry {entry} inserted {inserted} rows")
    return entry, len(parts)


def read(repo):
    """Every complete entry for the repository, in the order each was completed."""
    entries = {}
    for row in rows(f"SELECT id, entry, chunk, last, body FROM {TABLE} WHERE repo = {text(repo_name(repo))} ORDER BY id"):
        try:
            item = (int(row["id"]), int(row["chunk"]), int(row["last"]), str(row["body"]))
        except (KeyError, TypeError, ValueError) as exc:
            raise StoreError(f"unexpected verdict row: {str(row)[:200]}") from exc
        entries.setdefault(str(row["entry"]), []).append(item)
    complete = []
    for parts in entries.values():
        parts.sort(key=lambda part: part[1])
        lasts = [part[2] for part in parts]
        # A writer that died mid-entry leaves a gap or no last chunk: skip it.
        if [part[1] for part in parts] == list(range(len(parts))) and lasts[-1] and not any(lasts[:-1]):
            complete.append((parts[-1][0], "".join(part[3] for part in parts)))
    return "".join(body for _, body in sorted(complete))


def init():
    """Creates the table and its append-only triggers if absent."""
    write(
        f"CREATE TABLE IF NOT EXISTS {TABLE} ("
        "id BIGINT AUTO_INCREMENT PRIMARY KEY, "
        "repo VARCHAR(255) NOT NULL, "
        "entry CHAR(32) NOT NULL, "
        "chunk INT NOT NULL, "
        "last BOOLEAN NOT NULL, "
        "recorded_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6), "
        "recorded_host VARCHAR(255) NOT NULL, "
        "body LONGTEXT NOT NULL, "
        "UNIQUE KEY entry_chunk (entry, chunk), "
        "KEY repo_id (repo, id))"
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
