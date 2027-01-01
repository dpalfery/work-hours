#!/usr/bin/env python3
"""Work Hours sync service: relays changed records between Macs over Tailscale."""

import argparse
import hmac
import ipaddress
import json
import os
import re
import secrets
import signal
import socket
import sqlite3
import sys
import threading
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

MAX_BODY = 8 * 1024 * 1024
MAX_RECORDS = 2000
DEFAULT_LIMIT = 2000
MAX_LIMIT = 2000
MAX_CONCURRENT_CONNECTIONS = 16

TABLES = frozenset(
    (
        "evidence",
        "projects",
        "codes",
        "rules",
        "corrections",
        "confirmations",
        "settings",
    )
)
RECORD_FIELDS = frozenset(("table", "id", "updatedAt", "machine", "deleted", "body"))
EVIDENCE_FIELDS = frozenset(("id", "kind", "start", "end", "project", "machine", "app"))
MAX_STRING_LENGTH = 500

_TIME_RE = re.compile(
    r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})"
    r"(?:\.(\d{1,9}))?(Z|[+-]00:00)$"
)
_DIGITS_RE = re.compile(r"^[0-9]+$")
_EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)


class ValidationError(ValueError):
    """A record did not match the sync contract."""


def parse_time_ns(value):
    """Parses an ISO 8601 UTC timestamp into integer nanoseconds since the epoch."""
    if not isinstance(value, str):
        raise ValidationError("updatedAt must be a string")
    match = _TIME_RE.match(value)
    if not match:
        raise ValidationError("updatedAt must be ISO 8601 UTC with milliseconds")
    try:
        year, month, day, hour, minute, second = (
            int(match.group(i)) for i in range(1, 7)
        )
        moment = datetime(year, month, day, hour, minute, second, tzinfo=timezone.utc)
    except ValueError:
        raise ValidationError("updatedAt is not a valid time") from None
    delta = moment - _EPOCH
    seconds = delta.days * 86400 + delta.seconds
    nanos = seconds * 1_000_000_000
    fraction = match.group(7)
    if fraction:
        nanos += int(fraction.ljust(9, "0")[:9])
    return nanos


def _check_text(value, name):
    if not isinstance(value, str) or not value:
        raise ValidationError(name + " must be a non-empty string")
    if len(value) > MAX_STRING_LENGTH:
        raise ValidationError(name + " is too long")
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        raise ValidationError(name + " is not valid text") from None


def _check_evidence_body(body):
    for key, value in body.items():
        if not isinstance(key, str) or key not in EVIDENCE_FIELDS:
            raise ValidationError("evidence body has a field that is not allowed")
        if value is None:
            continue
        if not isinstance(value, str):
            raise ValidationError("evidence body values must be strings or null")
        if len(value) > MAX_STRING_LENGTH:
            raise ValidationError("evidence body string is too long")


def validate_record(raw):
    """Validates one record and returns the normalized form used by the store."""
    if not isinstance(raw, dict):
        raise ValidationError("record must be an object")
    keys = set(raw.keys())
    if keys != RECORD_FIELDS:
        if RECORD_FIELDS - keys:
            raise ValidationError("record is missing required fields")
        raise ValidationError("record has unknown fields")

    table = raw["table"]
    if not isinstance(table, str) or table not in TABLES:
        raise ValidationError("unknown table")

    record_id = raw["id"]
    _check_text(record_id, "id")

    updated_at = raw["updatedAt"]
    updated_ns = parse_time_ns(updated_at)

    machine = raw["machine"]
    _check_text(machine, "machine")

    deleted = raw["deleted"]
    if type(deleted) is not bool:
        raise ValidationError("deleted must be a boolean")

    body = raw["body"]
    if deleted:
        if body is not None:
            raise ValidationError("body must be null when deleted is true")
        body_json = None
    else:
        if not isinstance(body, dict):
            raise ValidationError("body must be an object")
        if table == "evidence":
            _check_evidence_body(body)
        try:
            body_json = json.dumps(
                body, separators=(",", ":"), ensure_ascii=True, allow_nan=False
            )
        except TypeError, ValueError, RecursionError:
            raise ValidationError("body is not valid JSON") from None

    return {
        "table": table,
        "id": record_id,
        "updatedAt": updated_at,
        "updatedNs": updated_ns,
        "machine": machine,
        "deleted": deleted,
        "bodyJson": body_json,
    }


class Store:
    """SQLite store, serialized with one lock so sequence numbers stay unique."""

    def __init__(self, path):
        self.path = path
        self._lock = threading.Lock()
        previous_umask = os.umask(0o077)
        try:
            if path != ":memory:":
                parent = os.path.dirname(os.path.abspath(path))
                if parent and not os.path.isdir(parent):
                    os.makedirs(parent, exist_ok=True)
                fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
                os.close(fd)
                os.chmod(path, 0o600)
            self._conn = sqlite3.connect(
                path,
                check_same_thread=False,
                isolation_level=None,
                timeout=30.0,
            )
            self._conn.row_factory = sqlite3.Row
            self._conn.execute("PRAGMA busy_timeout=30000")
            self._conn.execute("PRAGMA journal_mode=WAL")
            self._conn.execute("PRAGMA synchronous=FULL")
            self._conn.execute(
                "CREATE TABLE IF NOT EXISTS records ("
                "tbl TEXT NOT NULL, "
                "id TEXT NOT NULL, "
                "updated_at TEXT NOT NULL, "
                "updated_ns INTEGER NOT NULL, "
                "machine TEXT NOT NULL, "
                "deleted INTEGER NOT NULL CHECK (deleted IN (0, 1)), "
                "body TEXT, "
                "seq INTEGER NOT NULL, "
                "PRIMARY KEY (tbl, id))"
            )
            self._conn.execute(
                "CREATE INDEX IF NOT EXISTS records_seq_idx ON records(seq)"
            )
            self._conn.execute(
                "CREATE TABLE IF NOT EXISTS meta ("
                "key TEXT PRIMARY KEY, value INTEGER NOT NULL)"
            )
            self._conn.execute(
                "CREATE TABLE IF NOT EXISTS store_info ("
                "singleton INTEGER PRIMARY KEY CHECK (singleton = 1), "
                "store_id TEXT NOT NULL)"
            )
            row = self._conn.execute(
                "SELECT value FROM meta WHERE key = 'last_seq'"
            ).fetchone()
            max_seq = self._conn.execute(
                "SELECT COALESCE(MAX(seq), 0) AS m FROM records"
            ).fetchone()["m"]
            if row is None:
                self._conn.execute(
                    "INSERT INTO meta(key, value) VALUES('last_seq', ?)", (max_seq,)
                )
            elif row["value"] < max_seq:
                self._conn.execute(
                    "UPDATE meta SET value = ? WHERE key = 'last_seq'", (max_seq,)
                )
            store_row = self._conn.execute(
                "SELECT store_id FROM store_info WHERE singleton = 1"
            ).fetchone()
            if store_row is None:
                self._conn.execute(
                    "INSERT OR IGNORE INTO store_info(singleton, store_id) "
                    "VALUES(1, ?)",
                    (secrets.token_hex(16),),
                )
                store_row = self._conn.execute(
                    "SELECT store_id FROM store_info WHERE singleton = 1"
                ).fetchone()
            if not store_row["store_id"]:
                self._conn.execute(
                    "UPDATE store_info SET store_id = ? WHERE singleton = 1",
                    (secrets.token_hex(16),),
                )
                store_row = self._conn.execute(
                    "SELECT store_id FROM store_info WHERE singleton = 1"
                ).fetchone()
            self.store_id = store_row["store_id"]
        finally:
            os.umask(previous_umask)
        self._secure_files()

    def _secure_files(self):
        if self.path == ":memory:":
            return
        for candidate in (self.path, self.path + "-wal", self.path + "-shm"):
            try:
                os.chmod(candidate, 0o600)
            except FileNotFoundError:
                pass

    def push(self, records):
        with self._lock:
            conn = self._conn
            conn.execute("BEGIN IMMEDIATE")
            try:
                row = conn.execute(
                    "SELECT value FROM meta WHERE key = 'last_seq'"
                ).fetchone()
                seq = row["value"] if row is not None else 0
                accepted = 0
                ignored = 0
                for record in records:
                    existing = conn.execute(
                        "SELECT updated_ns, machine FROM records "
                        "WHERE tbl = ? AND id = ?",
                        (record["table"], record["id"]),
                    ).fetchone()
                    if existing is not None:
                        incoming_ns = record["updatedNs"]
                        existing_ns = existing["updated_ns"]
                        if incoming_ns < existing_ns:
                            ignored += 1
                            continue
                        if (
                            incoming_ns == existing_ns
                            and record["machine"] <= existing["machine"]
                        ):
                            ignored += 1
                            continue
                    seq += 1
                    conn.execute(
                        "INSERT INTO records"
                        "(tbl, id, updated_at, updated_ns, machine, deleted, body, seq)"
                        " VALUES(?, ?, ?, ?, ?, ?, ?, ?)"
                        " ON CONFLICT(tbl, id) DO UPDATE SET "
                        "updated_at = excluded.updated_at, "
                        "updated_ns = excluded.updated_ns, "
                        "machine = excluded.machine, "
                        "deleted = excluded.deleted, "
                        "body = excluded.body, "
                        "seq = excluded.seq",
                        (
                            record["table"],
                            record["id"],
                            record["updatedAt"],
                            record["updatedNs"],
                            record["machine"],
                            1 if record["deleted"] else 0,
                            record["bodyJson"],
                            seq,
                        ),
                    )
                    accepted += 1
                conn.execute("UPDATE meta SET value = ? WHERE key = 'last_seq'", (seq,))
                conn.execute("COMMIT")
            except Exception:
                conn.execute("ROLLBACK")
                raise
            return accepted, ignored, seq

    def pull(self, since, limit):
        with self._lock:
            rows = self._conn.execute(
                "SELECT tbl, id, updated_at, machine, deleted, body, seq "
                "FROM records WHERE seq > ? ORDER BY seq ASC LIMIT ?",
                (since, limit + 1),
            ).fetchall()
            more = len(rows) > limit
            if more:
                rows = rows[:limit]
            records = []
            for row in rows:
                deleted = bool(row["deleted"])
                body = None
                if not deleted and row["body"] is not None:
                    body = json.loads(row["body"])
                records.append(
                    {
                        "table": row["tbl"],
                        "id": row["id"],
                        "updatedAt": row["updated_at"],
                        "machine": row["machine"],
                        "deleted": deleted,
                        "body": body,
                    }
                )
            seq = rows[-1]["seq"] if rows else since
            return records, seq, more

    def close(self):
        with self._lock:
            self._conn.close()


class HoursHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, server_address, handler_class, store, token, log_stream=None):
        self.store = store
        self.token_bytes = token.encode("utf-8")
        self.log_stream = sys.stderr if log_stream is None else log_stream
        self._log_lock = threading.Lock()
        self._store_closed = False
        # Cap accepted connections, not just dispatched requests: a permit is
        # held from accept until the connection thread ends, so slow-header
        # connections cannot accumulate unbounded threads.
        self._concurrency_semaphore = threading.BoundedSemaphore(
            MAX_CONCURRENT_CONNECTIONS
        )
        super().__init__(server_address, handler_class)

    def process_request(self, request, client_address):
        if not self._concurrency_semaphore.acquire(blocking=False):
            self._reject_overloaded(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._concurrency_semaphore.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._concurrency_semaphore.release()

    def _reject_overloaded(self, request):
        self.log_event("-", "-", 503)
        body = b'{"error":"too many concurrent requests"}'
        response = (
            b"HTTP/1.0 503 Service Unavailable\r\n"
            b"Content-Type: application/json\r\n"
            b"Content-Length: " + str(len(body)).encode("ascii") + b"\r\n"
            b"Cache-Control: no-store\r\n"
            b"X-Content-Type-Options: nosniff\r\n"
            b"Connection: close\r\n\r\n" + body
        )
        try:
            request.sendall(response)
        except OSError:
            pass
        self.shutdown_request(request)

    def log_event(self, method, path, status):
        line = f"{method} {path} {status}\n"
        with self._log_lock:
            try:
                self.log_stream.write(line)
                self.log_stream.flush()
            except Exception:  # noqa: S110  # logging must never break a request
                pass

    def server_close(self):
        super().server_close()
        if not self._store_closed:
            self._store_closed = True
            self.store.close()


class HoursHandler(BaseHTTPRequestHandler):
    server_version = "HoursSync/1.0"
    sys_version = ""
    protocol_version = "HTTP/1.0"
    timeout = 30
    server: HoursHTTPServer

    def log_message(self, format, *args):
        pass

    def log_error(self, format, *args):
        pass

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def do_HEAD(self):
        self._handle("HEAD")

    def do_PUT(self):
        self._handle("PUT")

    def do_DELETE(self):
        self._handle("DELETE")

    def do_PATCH(self):
        self._handle("PATCH")

    def do_OPTIONS(self):
        self._handle("OPTIONS")

    def _handle(self, method):
        self._dispatch(method)

    def _dispatch(self, method):
        try:
            parsed = urlsplit(self.path)
        except ValueError:
            self._respond(400, {"error": "invalid request target"}, "-")
            return
        path = parsed.path
        if method == "GET" and path == "/v1/health":
            self._respond(200, {"ok": True}, path)
            return
        if not self._authorized():
            self._respond(401, {"error": "unauthorized"}, path)
            return
        if method == "POST" and path == "/v1/push":
            self._handle_push(path)
            return
        if method == "GET" and path == "/v1/pull":
            self._handle_pull(parsed, path)
            return
        self._respond(404, {"error": "not found"}, path)

    def _authorized(self):
        header = self.headers.get("Authorization")
        if not header:
            return False
        parts = header.split(None, 1)
        if len(parts) != 2 or parts[0].lower() != "bearer":
            return False
        candidate = parts[1].strip()
        try:
            candidate_bytes = candidate.encode("utf-8")
        except UnicodeEncodeError:
            return False
        return hmac.compare_digest(self.server.token_bytes, candidate_bytes)

    def _respond(self, status, payload, path):
        data = json.dumps(payload, separators=(",", ":"), ensure_ascii=True).encode(
            "utf-8"
        )
        # Log before responding so a client that has read its response
        # always sees the request in the log stream.
        self.server.log_event(self.command, path, status)
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(data)
            except BrokenPipeError, ConnectionResetError:
                pass

    def _read_body(self, path):
        transfer_encoding = self.headers.get("Transfer-Encoding")
        if transfer_encoding is not None and transfer_encoding.strip():
            self._respond(400, {"error": "Content-Length required"}, path)
            return None
        values = self.headers.get_all("Content-Length") or []
        if len(values) != 1:
            self._respond(400, {"error": "Content-Length required"}, path)
            return None
        raw_length = values[0].strip()
        if not _DIGITS_RE.match(raw_length):
            self._respond(400, {"error": "invalid Content-Length"}, path)
            return None
        trimmed = raw_length.lstrip("0") or "0"
        if len(trimmed) > 20:
            self._respond(413, {"error": "request body too large"}, path)
            return None
        length = int(trimmed)
        if length > MAX_BODY:
            self._respond(413, {"error": "request body too large"}, path)
            return None
        data = self.rfile.read(length)
        if len(data) != length:
            self._respond(400, {"error": "incomplete body"}, path)
            return None
        return data

    @staticmethod
    def _reject_constant(value):
        raise ValueError("invalid JSON constant " + value)

    def _handle_push(self, path):
        raw = self._read_body(path)
        if raw is None:
            return
        try:
            text = raw.decode("utf-8")
            payload = json.loads(text, parse_constant=self._reject_constant)
        except UnicodeDecodeError, ValueError, RecursionError:
            self._respond(400, {"error": "invalid JSON"}, path)
            return
        if not isinstance(payload, dict) or not isinstance(
            payload.get("records"), list
        ):
            self._respond(
                400, {"error": "expected an object with a records list"}, path
            )
            return
        raw_records = payload["records"]
        if len(raw_records) > MAX_RECORDS:
            self._respond(422, {"error": "too many records"}, path)
            return
        normalized = []
        try:
            for index, raw_record in enumerate(raw_records):
                try:
                    normalized.append(validate_record(raw_record))
                except ValidationError as exc:
                    raise ValidationError(f"record {index}: {exc}") from None
        except ValidationError as exc:
            self._respond(422, {"error": str(exc)}, path)
            return
        accepted, ignored, seq = self.server.store.push(normalized)
        self._respond(
            200,
            {
                "accepted": accepted,
                "ignored": ignored,
                "seq": seq,
                "store": self.server.store.store_id,
            },
            path,
        )

    def _handle_pull(self, parsed, path):
        query = parse_qs(parsed.query, keep_blank_values=True)

        def single(name):
            values = query.get(name)
            if values is None:
                return None
            if len(values) != 1:
                raise ValueError("repeated parameter")
            return values[0]

        try:
            since_raw = single("since")
            limit_raw = single("limit")
        except ValueError:
            self._respond(400, {"error": "invalid query parameter"}, path)
            return

        if since_raw is None:
            since = 0
        else:
            if not _DIGITS_RE.match(since_raw):
                self._respond(400, {"error": "invalid since"}, path)
                return
            trimmed = since_raw.lstrip("0") or "0"
            if len(trimmed) > 19 or (
                len(trimmed) == 19 and int(trimmed) > 9223372036854775807
            ):
                self._respond(400, {"error": "invalid since"}, path)
                return
            since = int(trimmed)

        if limit_raw is None:
            limit = DEFAULT_LIMIT
        else:
            if not _DIGITS_RE.match(limit_raw):
                self._respond(400, {"error": "invalid limit"}, path)
                return
            trimmed = limit_raw.lstrip("0") or "0"
            if len(trimmed) > 4:
                limit = MAX_LIMIT
            else:
                limit = int(trimmed)
                if limit < 1:
                    self._respond(400, {"error": "invalid limit"}, path)
                    return
                if limit > MAX_LIMIT:
                    limit = MAX_LIMIT

        records, seq, more = self.server.store.pull(since, limit)
        self._respond(
            200,
            {
                "records": records,
                "seq": seq,
                "more": more,
                "store": self.server.store.store_id,
            },
            path,
        )


def is_loopback_host(host):
    """True for localhost and loopback IP addresses."""
    if not host:
        return False
    candidate = host.strip()
    if candidate.lower() == "localhost":
        return True
    if candidate.startswith("[") and candidate.endswith("]"):
        candidate = candidate[1:-1]
    try:
        return ipaddress.ip_address(candidate).is_loopback
    except ValueError:
        return False


def resolve_token(env=None, token_file=None):
    """Returns the bearer token from the token file or HOURS_TOKEN."""
    env = os.environ if env is None else env
    if token_file:
        # Check and read the same descriptor so a replaced path cannot pass
        # the permission check with a different file.
        fd = os.open(token_file, os.O_RDONLY)
        try:
            if os.fstat(fd).st_mode & 0o077:
                raise ValueError(
                    "token file is readable by group or others; chmod 600 it first"
                )
            handle = os.fdopen(fd, encoding="utf-8")
            fd = -1
            with handle:
                token = handle.read().strip()
        finally:
            if fd >= 0:
                os.close(fd)
    else:
        token = (env.get("HOURS_TOKEN") or "").strip()
    if not token:
        raise ValueError("no token: set HOURS_TOKEN or pass --token-file")
    return token


def make_server(host, port, db_path, token, allow_remote=False, log_stream=None):
    """Creates the HTTP server (not yet serving); caller closes it when done."""
    if not token:
        raise ValueError("a token is required")
    if not allow_remote and not is_loopback_host(host):
        raise ValueError("refusing non-loopback host without --allow-remote")
    store = Store(db_path)
    server_class = HoursHTTPServer
    if ":" in host:

        class HoursHTTPServerV6(HoursHTTPServer):
            address_family = socket.AF_INET6

        server_class = HoursHTTPServerV6
    try:
        return server_class((host, port), HoursHandler, store, token, log_stream)
    except Exception:
        store.close()
        raise


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Work Hours sync service")
    parser.add_argument("--db", required=True, help="path to the SQLite database file")
    parser.add_argument(
        "--host", default="127.0.0.1", help="address to listen on (default 127.0.0.1)"
    )
    parser.add_argument(
        "--port", type=int, default=8787, help="port to listen on (default 8787)"
    )
    parser.add_argument("--token-file", help="file holding the bearer token")
    parser.add_argument(
        "--allow-remote",
        action="store_true",
        help="allow binding a non-loopback address",
    )
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    if not args.allow_remote and not is_loopback_host(args.host):
        sys.stderr.write("refusing non-loopback host without --allow-remote\n")
        return 2
    try:
        token = resolve_token(os.environ, args.token_file)
    except (OSError, ValueError) as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 2
    try:
        server = make_server(
            args.host, args.port, args.db, token, allow_remote=args.allow_remote
        )
    except (OSError, ValueError, sqlite3.Error) as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 2

    def stop(signum, frame):
        raise KeyboardInterrupt

    try:
        signal.signal(signal.SIGTERM, stop)
    except ValueError, OSError:
        pass
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
