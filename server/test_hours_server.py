import io
import json
import os
import socket
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.client import HTTPConnection

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hours_server  # noqa: E402

_UNSET = object()


def make_record(
    table="evidence",
    id="e1",
    updated_at="2026-12-22T21:37:00.000Z",
    machine="StudioMac",
    deleted=False,
    body=_UNSET,
):
    if body is _UNSET:
        if deleted:
            body = None
        elif table == "evidence":
            body = {
                "id": id,
                "kind": "commit",
                "start": updated_at,
                "end": updated_at,
                "project": "proj",
                "machine": machine,
                "app": "Terminal",
            }
        else:
            body = {"name": id}
    return {
        "table": table,
        "id": id,
        "updatedAt": updated_at,
        "machine": machine,
        "deleted": deleted,
        "body": body,
    }


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def raw_request(port, request_bytes, timeout=10):
    sock = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    try:
        sock.sendall(request_bytes)
        try:
            sock.shutdown(socket.SHUT_WR)
        except OSError:
            pass
        chunks = []
        while True:
            data = sock.recv(65536)
            if not data:
                break
            chunks.append(data)
    finally:
        sock.close()
    raw = b"".join(chunks)
    head, _, body = raw.partition(b"\r\n\r\n")
    lines = head.split(b"\r\n")
    status = int(lines[0].split()[1])
    headers = {}
    for line in lines[1:]:
        key, _, value = line.partition(b":")
        headers[key.decode("latin-1").strip().lower()] = value.decode("latin-1").strip()
    return status, headers, body


class ServerHarness:
    def __init__(
        self, db_path, token="secret-token", log_stream=None, host="127.0.0.1"
    ):
        self.token = token
        if log_stream is None:
            log_stream = io.StringIO()
        self.server = hours_server.make_server(
            host=host,
            port=0,
            db_path=db_path,
            token=token,
            allow_remote=False,
            log_stream=log_stream,
        )
        self.port = self.server.server_address[1]
        self.store_id = self.server.store.store_id
        self.thread = threading.Thread(
            target=self.server.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        self.thread.start()

    def stop(self):
        if self.server is None:
            return
        server = self.server
        self.server = None
        server.shutdown()
        server.server_close()
        self.thread.join(timeout=10)

    def request(self, method, path, body=None, token=_UNSET, headers=None):
        conn = HTTPConnection("127.0.0.1", self.port, timeout=15)
        try:
            hdrs = dict(headers or {})
            if token is _UNSET:
                token = self.token
            if token is not None and "Authorization" not in hdrs:
                hdrs["Authorization"] = "Bearer " + token
            if body is None:
                data = None
            elif isinstance(body, (dict, list)):
                data = json.dumps(body).encode("utf-8")
            elif isinstance(body, str):
                data = body.encode("utf-8")
            else:
                data = body
            conn.request(method, path, body=data, headers=hdrs)
            resp = conn.getresponse()
            raw = resp.read()
            status = resp.status
        finally:
            conn.close()
        parsed = None
        if raw:
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except UnicodeDecodeError, ValueError:
                parsed = None
        return status, parsed


class HoursServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.db = os.path.join(self.tmp.name, "hours.db")
        self.harness = None

    def start(self, db_path=None, token="secret-token", log_stream=None):
        harness = ServerHarness(
            self.db if db_path is None else db_path, token=token, log_stream=log_stream
        )
        self.addCleanup(harness.stop)
        return harness

    # --- health and auth ---

    def test_health_needs_no_token(self):
        h = self.start()
        status, body = h.request("GET", "/v1/health", token=None)
        self.assertEqual((status, body), (200, {"ok": True}))
        status, body = h.request("GET", "/v1/health", token="wrong")
        self.assertEqual((status, body), (200, {"ok": True}))

    def test_concurrency_cap_returns_503(self):
        h = self.start()
        semaphore = h.server._concurrency_semaphore
        acquired = 0
        try:
            while semaphore.acquire(blocking=False):
                acquired += 1
            self.assertEqual(acquired, hours_server.MAX_CONCURRENT_CONNECTIONS)
            status, body = h.request("GET", "/v1/health", token=None)
            self.assertEqual(status, 503)
            self.assertEqual(body, {"error": "too many concurrent requests"})
        finally:
            for _ in range(acquired):
                semaphore.release()

    def test_slow_header_connections_consume_concurrency_cap(self):
        h = self.start()
        sockets = []
        try:
            for _ in range(hours_server.MAX_CONCURRENT_CONNECTIONS):
                sockets.append(
                    socket.create_connection(("127.0.0.1", h.port), timeout=5)
                )
            status = 200
            deadline = time.monotonic() + 5
            while status != 503 and time.monotonic() < deadline:
                status, _ = h.request("GET", "/v1/health", token=None)
            self.assertEqual(status, 503)
        finally:
            for sock in sockets:
                sock.close()
        status = 503
        deadline = time.monotonic() + 5
        while status != 200 and time.monotonic() < deadline:
            status, _ = h.request("GET", "/v1/health", token=None)
        self.assertEqual(status, 200)

    def test_responses_carry_nosniff_header(self):
        h = self.start()
        status, headers, _ = raw_request(
            h.port, b"GET /v1/health HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n"
        )
        self.assertEqual(status, 200)
        self.assertEqual(headers.get("x-content-type-options"), "nosniff")

    def test_auth_required_for_everything_else(self):
        h = self.start()
        push_body = {"records": []}
        for token, headers in [
            (None, None),
            ("wrong", None),
            (None, {"Authorization": "Basic abc"}),
            (None, {"Authorization": "Bearer"}),
            (None, {"Authorization": "Bearer "}),
        ]:
            status, body = h.request(
                "POST", "/v1/push", body=push_body, token=token, headers=headers
            )
            self.assertEqual(status, 401)
            self.assertIsInstance(body.get("error"), str)
            status, _ = h.request("GET", "/v1/pull", token=token, headers=headers)
            self.assertEqual(status, 401)
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(status, 200)
        status, _ = h.request("GET", "/v1/does-not-exist")
        self.assertEqual(status, 404)
        status, _ = h.request("GET", "/v1/does-not-exist", token=None)
        self.assertEqual(status, 401)
        status, _ = h.request("GET", "/v1/push")
        self.assertEqual(status, 404)
        status, _ = h.request("POST", "/v1/pull", body={})
        self.assertEqual(status, 404)

    # --- push and pull basics ---

    def test_push_and_pull_all_tables(self):
        h = self.start()
        tables = [
            "evidence",
            "projects",
            "codes",
            "rules",
            "corrections",
            "confirmations",
            "settings",
        ]
        records = [make_record(table=t, id="id-" + t) for t in tables]
        status, body = h.request("POST", "/v1/push", body={"records": records})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 7, "ignored": 0, "seq": 7, "store": h.store_id}),
        )
        status, body = h.request("GET", "/v1/pull?since=0")
        self.assertEqual(status, 200)
        self.assertEqual(body["records"], records)
        self.assertEqual(body["seq"], 7)
        self.assertEqual(body["more"], False)
        status, body = h.request("GET", "/v1/pull?since=7")
        self.assertEqual(
            body, {"records": [], "seq": 7, "more": False, "store": h.store_id}
        )

    def test_settings_workday_round_trips(self):
        h = self.start()
        record = make_record(
            table="settings",
            id="workday",
            body={"item": {"days": ["mon", "tue"], "from": "09:00", "to": "17:00"}},
        )
        status, body = h.request("POST", "/v1/push", body={"records": [record]})
        self.assertEqual(status, 200)
        self.assertEqual(body["accepted"], 1)
        status, body = h.request("GET", "/v1/pull?since=0")
        self.assertEqual(status, 200)
        self.assertEqual(body["records"], [record])

    def test_empty_push(self):
        h = self.start()
        status, body = h.request("POST", "/v1/push", body={"records": []})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 0, "ignored": 0, "seq": 0, "store": h.store_id}),
        )
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(
            body, {"records": [], "seq": 0, "more": False, "store": h.store_id}
        )

    def test_repeated_and_out_of_order_pushes(self):
        h = self.start()
        r1 = make_record(id="e1", updated_at="2026-12-22T20:00:00.000Z")
        status, body = h.request("POST", "/v1/push", body={"records": [r1]})
        self.assertEqual(
            body, {"accepted": 1, "ignored": 0, "seq": 1, "store": h.store_id}
        )
        status, body = h.request("POST", "/v1/push", body={"records": [r1]})
        self.assertEqual(
            body, {"accepted": 0, "ignored": 1, "seq": 1, "store": h.store_id}
        )
        older = make_record(
            id="e1", updated_at="2026-12-22T19:00:00.000Z", machine="Zzz"
        )
        status, body = h.request("POST", "/v1/push", body={"records": [older]})
        self.assertEqual(
            body, {"accepted": 0, "ignored": 1, "seq": 1, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull?since=0")
        self.assertEqual(body["records"], [r1])
        self.assertEqual(body["seq"], 1)
        newer = make_record(
            id="e1",
            updated_at="2026-12-22T21:00:00.000Z",
            body={
                "id": "e1",
                "kind": "prompt",
                "start": "2026-12-22T21:00:00.000Z",
                "end": "2026-12-22T21:00:00.000Z",
                "project": "proj",
                "machine": "StudioMac",
                "app": "Code",
            },
        )
        status, body = h.request("POST", "/v1/push", body={"records": [newer]})
        self.assertEqual(
            body, {"accepted": 1, "ignored": 0, "seq": 2, "store": h.store_id}
        )
        status, body = h.request("POST", "/v1/push", body={"records": [r1]})
        self.assertEqual(
            body, {"accepted": 0, "ignored": 1, "seq": 2, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull?since=0")
        self.assertEqual(body["records"], [newer])
        self.assertEqual(body["seq"], 2)
        status, body = h.request("GET", "/v1/pull?since=1")
        self.assertEqual(body["records"], [newer])

    def test_tie_uses_larger_machine_name(self):
        h = self.start()
        t = "2026-12-22T21:37:00.000Z"
        base = make_record(
            table="projects",
            id="p1",
            updated_at=t,
            machine="Beta",
            body={"name": "Beta"},
        )
        lower = make_record(
            table="projects",
            id="p1",
            updated_at=t,
            machine="Alpha",
            body={"name": "Alpha"},
        )
        higher = make_record(
            table="projects",
            id="p1",
            updated_at=t,
            machine="Gamma",
            body={"name": "Gamma"},
        )
        same = make_record(
            table="projects",
            id="p1",
            updated_at=t,
            machine="Gamma",
            body={"name": "Other"},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [base]})[1],
            {"accepted": 1, "ignored": 0, "seq": 1, "store": h.store_id},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [lower]})[1],
            {"accepted": 0, "ignored": 1, "seq": 1, "store": h.store_id},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [higher]})[1],
            {"accepted": 1, "ignored": 0, "seq": 2, "store": h.store_id},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [same]})[1],
            {"accepted": 0, "ignored": 1, "seq": 2, "store": h.store_id},
        )
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(body["records"], [higher])
        self.assertEqual(body["seq"], 2)

    def test_times_are_parsed_before_comparing(self):
        h = self.start()
        # "…00Z" and "…00.000Z" are the same instant; as text ".000Z" sorts before "Z".
        first = make_record(
            table="codes",
            id="c1",
            updated_at="2026-12-22T21:37:00Z",
            machine="Alpha",
            body={"code": "C1"},
        )
        tie = make_record(
            table="codes",
            id="c1",
            updated_at="2026-12-22T21:37:00.000Z",
            machine="Beta",
            body={"code": "C1B"},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [first]})[1],
            {"accepted": 1, "ignored": 0, "seq": 1, "store": h.store_id},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [tie]})[1],
            {"accepted": 1, "ignored": 0, "seq": 2, "store": h.store_id},
        )
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(body["records"], [tie])
        # Equivalent UTC offset form is also parsed, not compared as text.
        same_instant = make_record(
            table="codes",
            id="c1",
            updated_at="2026-12-22T21:37:00.000+00:00",
            machine="Aardvark",
            body={"code": "old"},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [same_instant]})[1],
            {"accepted": 0, "ignored": 1, "seq": 2, "store": h.store_id},
        )
        bad_offset = make_record(
            table="codes", id="c1", updated_at="2026-12-22T21:37:00.000+02:00"
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [bad_offset]})[0], 422
        )

    def test_deletes_and_undeletes(self):
        h = self.start()
        r1 = make_record(
            table="rules",
            id="r1",
            updated_at="2026-12-22T20:00:00.000Z",
            body={"title": "rule"},
        )
        deleted = make_record(
            table="rules", id="r1", updated_at="2026-12-22T21:00:00.000Z", deleted=True
        )
        resurrected = make_record(
            table="rules",
            id="r1",
            updated_at="2026-12-22T22:00:00.000Z",
            body={"title": "back"},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [r1]})[1]["seq"], 1
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [deleted]})[1]["seq"], 2
        )
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(body["records"], [deleted])
        self.assertIsNone(body["records"][0]["body"])
        self.assertTrue(body["records"][0]["deleted"])
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [r1]})[1],
            {"accepted": 0, "ignored": 1, "seq": 2, "store": h.store_id},
        )
        self.assertEqual(
            h.request("POST", "/v1/push", body={"records": [resurrected]})[1]["seq"], 3
        )
        status, body = h.request("GET", "/v1/pull?since=2")
        self.assertEqual(body["records"], [resurrected])

    # --- validation ---

    def test_rejected_extra_evidence_key_and_atomic_push(self):
        h = self.start()
        good = make_record(id="e1")
        bad = make_record(
            id="e2",
            body={
                "id": "e2",
                "kind": "commit",
                "start": "2026-12-22T21:37:00.000Z",
                "end": "2026-12-22T21:37:00.000Z",
                "project": "proj",
                "machine": "StudioMac",
                "app": "Terminal",
                "title": "TOPSECRET",
            },
        )
        status, body = h.request("POST", "/v1/push", body={"records": [good, bad]})
        self.assertEqual(status, 422)
        self.assertIsInstance(body.get("error"), str)
        self.assertNotIn("TOPSECRET", json.dumps(body))
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(
            body, {"records": [], "seq": 0, "more": False, "store": h.store_id}
        )
        for bad_key in ("localDetail", "path", "prompt"):
            rec = make_record(id="e3")
            rec["body"][bad_key] = "TOPSECRET"
            status, body = h.request("POST", "/v1/push", body={"records": [rec]})
            self.assertEqual(status, 422)
            self.assertNotIn("TOPSECRET", json.dumps(body))

    def test_evidence_body_values_strings_or_null_and_length(self):
        h = self.start()
        ok = make_record(
            id="ok500",
            body={
                "id": "ok500",
                "kind": None,
                "start": "2026-12-22T21:37:00.000Z",
                "end": None,
                "project": "x" * 500,
                "machine": "",
                "app": None,
            },
        )
        status, body = h.request("POST", "/v1/push", body={"records": [ok]})
        self.assertEqual(status, 200)
        self.assertEqual(body["accepted"], 1)
        bad_bodies = [
            {"project": {"title": "hidden"}},
            {"project": ["list"]},
            {"project": 5},
            {"project": True},
            {"project": 1.5},
            {"project": "x" * 501},
            {"app": "y" * 501},
            {"id": {"nested": "id"}},
            {"kind": ["commit"]},
        ]
        for index, extra in enumerate(bad_bodies):
            with self.subTest(index=index):
                body = {"id": "bad", "kind": "commit"}
                body.update(extra)
                rec = make_record(id="bad", body=body)
                status, reply = h.request("POST", "/v1/push", body={"records": [rec]})
                self.assertEqual(status, 422)
                self.assertIsInstance(reply.get("error"), str)
                self.assertNotIn("hidden", json.dumps(reply))
                status, pulled = h.request("GET", "/v1/pull")
                self.assertEqual(pulled["records"], [ok])
        # Nested data and long strings are still fine outside evidence.
        other = make_record(
            table="rules",
            id="r1",
            body={
                "name": "n" * 501,
                "match": {"projects": ["p1", "p2"], "nested": {"x": 1}},
            },
        )
        status, body = h.request("POST", "/v1/push", body={"records": [other]})
        self.assertEqual(status, 200)
        self.assertEqual(body["accepted"], 1)

    def test_record_validation_errors(self):
        h = self.start()
        valid = make_record(id="ok")
        invalid_records = []
        bad = make_record()
        bad["table"] = "unknown"
        invalid_records.append(bad)
        bad = make_record()
        del bad["machine"]
        invalid_records.append(bad)
        bad = make_record()
        bad["extra"] = 1
        invalid_records.append(bad)
        bad = make_record()
        bad["id"] = ""
        invalid_records.append(bad)
        bad = make_record()
        bad["id"] = 5
        invalid_records.append(bad)
        bad = make_record()
        bad["machine"] = ""
        invalid_records.append(bad)
        bad = make_record()
        bad["machine"] = None
        invalid_records.append(bad)
        bad = make_record()
        bad["updatedAt"] = "not-a-time"
        invalid_records.append(bad)
        bad = make_record()
        bad["updatedAt"] = "2026-02-30T00:00:00.000Z"
        invalid_records.append(bad)
        bad = make_record()
        bad["updatedAt"] = 1700000000
        invalid_records.append(bad)
        bad = make_record()
        bad["deleted"] = "false"
        invalid_records.append(bad)
        bad = make_record()
        bad["deleted"] = 0
        invalid_records.append(bad)
        bad = make_record()
        bad["deleted"] = True
        bad["body"] = {}
        invalid_records.append(bad)
        bad = make_record()
        bad["deleted"] = False
        bad["body"] = None
        invalid_records.append(bad)
        bad = make_record()
        bad["body"] = []
        invalid_records.append(bad)
        bad = make_record()
        bad["body"] = "text"
        invalid_records.append(bad)
        bad = make_record(table="evidence")
        bad["body"] = None
        invalid_records.append(bad)
        bad = "not an object"
        invalid_records.append(bad)
        for index, bad in enumerate(invalid_records):
            with self.subTest(index=index):
                status, body = h.request(
                    "POST", "/v1/push", body={"records": [valid, bad]}
                )
                self.assertEqual(status, 422)
                self.assertIsInstance(body.get("error"), str)
                status, pulled = h.request("GET", "/v1/pull")
                self.assertEqual(
                    pulled,
                    {"records": [], "seq": 0, "more": False, "store": h.store_id},
                )

        # Evidence bodies may use any subset of the allowed keys.
        minimal = make_record(id="min")
        minimal["body"] = {"id": "min", "kind": "commit"}
        status, body = h.request("POST", "/v1/push", body={"records": [minimal]})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 1, "ignored": 0, "seq": 1, "store": h.store_id}),
        )

    def test_malformed_requests(self):
        h = self.start()
        raw_cases = [
            (b"{bad", 400),
            (b"[]", 400),
            (b'{"records": "x"}', 400),
            (b'{"records": []', 400),
            (b"\xff\xfe", 400),
            (b'{"records": [], "x": NaN}', 400),
            (b"", 400),
        ]
        for payload, expected in raw_cases:
            with self.subTest(payload=payload):
                status, body = h.request("POST", "/v1/push", body=payload)
                self.assertEqual(status, expected)
                self.assertIsInstance(body.get("error"), str)

    def test_malformed_request_target_gets_a_reply(self):
        status, _, body = raw_request(
            self.start().port,
            b"GET http://[::1/v1/health HTTP/1.1\r\n"
            b"Host: x\r\nConnection: close\r\n\r\n",
        )
        self.assertEqual(status, 400)
        self.assertIn("error", json.loads(body))

    def test_content_length_checked_before_body(self):
        h = self.start()
        port = h.port
        token = h.token
        base = (
            f"POST /v1/push HTTP/1.0\r\nHost: 127.0.0.1\r\n"
            f"Authorization: Bearer {token}\r\n"
        )
        # Oversized declared body: respond 413 without reading the body.
        status, _, body = raw_request(
            port, (base + "Content-Length: 8388609\r\n\r\n").encode("ascii")
        )
        self.assertEqual(status, 413)
        self.assertIsInstance(json.loads(body)["error"], str)
        # Missing Content-Length.
        status, _, body = raw_request(port, (base + "\r\n").encode("ascii"))
        self.assertEqual(status, 400)
        # Invalid Content-Length values.
        for value in ("abc", "-1", "1.5", ""):
            status, _, _ = raw_request(
                port, (base + f"Content-Length: {value}\r\n\r\n").encode("ascii")
            )
            self.assertEqual(status, 400)
        # Duplicate Content-Length.
        status, _, _ = raw_request(
            port,
            (base + "Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}").encode("ascii"),
        )
        self.assertEqual(status, 400)
        # Truncated body.
        status, _, _ = raw_request(
            port, (base + "Content-Length: 20\r\n\r\n{}").encode("ascii")
        )
        self.assertEqual(status, 400)
        # Chunked bodies are refused.
        status, _, _ = raw_request(
            port, (base + "Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n").encode("ascii")
        )
        self.assertEqual(status, 400)

    def test_max_records_and_limit(self):
        h = self.start()
        records = [
            make_record(table="projects", id=f"p{i}", body={"name": f"p{i}"})
            for i in range(2001)
        ]
        status, body = h.request("POST", "/v1/push", body={"records": records})
        self.assertEqual(status, 422)
        status, body = h.request("POST", "/v1/push", body={"records": records[:2000]})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 2000, "ignored": 0, "seq": 2000, "store": h.store_id}),
        )
        status, body = h.request("GET", "/v1/pull?limit=5000")
        self.assertEqual(status, 200)
        self.assertEqual(len(body["records"]), 2000)
        self.assertEqual(body["seq"], 2000)
        self.assertFalse(body["more"])
        status, body = h.request("POST", "/v1/push", body={"records": [records[2000]]})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 1, "ignored": 0, "seq": 2001, "store": h.store_id}),
        )
        status, body = h.request("GET", "/v1/pull?limit=5000")
        self.assertEqual(status, 200)
        self.assertEqual(len(body["records"]), 2000)
        self.assertEqual(body["seq"], 2000)
        self.assertTrue(body["more"])
        status, body = h.request("GET", "/v1/pull?since=2000&limit=5000")
        self.assertEqual(body["records"], [records[2000]])
        self.assertEqual(body["seq"], 2001)
        self.assertFalse(body["more"])

    # --- paging, ordering, updates ---

    def test_paging(self):
        h = self.start()
        records = [
            make_record(table="projects", id=f"p{i}", body={"name": f"p{i}"})
            for i in range(5)
        ]
        h.request("POST", "/v1/push", body={"records": records})
        status, body = h.request("GET", "/v1/pull?since=0&limit=2")
        self.assertEqual(
            body, {"records": records[0:2], "seq": 2, "more": True, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull?since=2&limit=2")
        self.assertEqual(
            body, {"records": records[2:4], "seq": 4, "more": True, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull?since=4&limit=2")
        self.assertEqual(
            body,
            {"records": records[4:5], "seq": 5, "more": False, "store": h.store_id},
        )
        status, body = h.request("GET", "/v1/pull?since=5&limit=2")
        self.assertEqual(
            body, {"records": [], "seq": 5, "more": False, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(
            body, {"records": records, "seq": 5, "more": False, "store": h.store_id}
        )

    def test_record_changed_twice_appears_once_at_latest_seq(self):
        h = self.start()
        a = make_record(
            table="projects",
            id="a",
            updated_at="2026-12-22T20:00:00.000Z",
            body={"v": 1},
        )
        b = make_record(
            table="projects",
            id="b",
            updated_at="2026-12-22T20:00:00.000Z",
            body={"v": 1},
        )
        a2 = make_record(
            table="projects",
            id="a",
            updated_at="2026-12-22T21:00:00.000Z",
            body={"v": 2},
        )
        h.request("POST", "/v1/push", body={"records": [a]})
        h.request("POST", "/v1/push", body={"records": [b]})
        h.request("POST", "/v1/push", body={"records": [a2]})
        status, body = h.request("GET", "/v1/pull?since=0")
        self.assertEqual(
            body, {"records": [b, a2], "seq": 3, "more": False, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull?since=1")
        self.assertEqual(
            body, {"records": [b, a2], "seq": 3, "more": False, "store": h.store_id}
        )
        status, body = h.request("GET", "/v1/pull?since=2")
        self.assertEqual(
            body, {"records": [a2], "seq": 3, "more": False, "store": h.store_id}
        )

    def test_pull_validation(self):
        h = self.start()
        for query in [
            "since=-1",
            "since=abc",
            "since=1.5",
            "since=",
            "since=0&since=1",
            "since=" + "9" * 30,
            "limit=0",
            "limit=-1",
            "limit=abc",
            "limit=",
            "limit=1.5",
        ]:
            with self.subTest(query=query):
                status, body = h.request("GET", "/v1/pull?" + query)
                self.assertEqual(status, 400)
                self.assertIsInstance(body.get("error"), str)
        status, body = h.request("GET", "/v1/pull?limit=" + "9" * 30)
        self.assertEqual(status, 200)
        self.assertEqual(
            body, {"records": [], "seq": 0, "more": False, "store": h.store_id}
        )

    # --- concurrency ---

    def test_simultaneous_pushes_get_unique_sequences(self):
        h = self.start()
        count = 12
        records = [
            make_record(table="projects", id=f"p{i}", body={"name": f"p{i}"})
            for i in range(count)
        ]
        barrier = threading.Barrier(count)
        results = [None] * count

        def worker(index):
            barrier.wait()
            results[index] = h.request(
                "POST", "/v1/push", body={"records": [records[index]]}
            )

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=20)
        for thread in threads:
            self.assertFalse(thread.is_alive())
        self.assertTrue(all(status == 200 for status, _ in results))
        self.assertTrue(
            all(body["accepted"] == 1 and body["ignored"] == 0 for _, body in results)
        )
        seqs = [body["seq"] for _, body in results]
        self.assertEqual(sorted(seqs), list(range(1, count + 1)))
        status, body = h.request("GET", "/v1/pull?limit=2000")
        self.assertEqual(len(body["records"]), count)
        self.assertEqual({r["id"] for r in body["records"]}, {r["id"] for r in records})
        self.assertEqual(body["seq"], count)

    def test_simultaneous_updates_to_one_record_keep_latest(self):
        h = self.start()
        count = 8
        t = "2026-12-22T21:37:00.000Z"
        barrier = threading.Barrier(count)
        results = [None] * count

        def worker(index):
            rec = make_record(
                table="rules",
                id="r1",
                updated_at=t,
                machine=f"Mac{index}",
                body={"n": index},
            )
            barrier.wait()
            results[index] = h.request("POST", "/v1/push", body={"records": [rec]})

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=20)
        for thread in threads:
            self.assertFalse(thread.is_alive())
        self.assertTrue(all(status == 200 for status, _ in results))
        accepted_seqs = sorted(
            body["seq"] for _, body in results if body["accepted"] == 1
        )
        total_accepted = sum(body["accepted"] for _, body in results)
        self.assertEqual(accepted_seqs, list(range(1, total_accepted + 1)))
        status, body = h.request("GET", "/v1/pull")
        self.assertEqual(len(body["records"]), 1)
        self.assertEqual(body["records"][0]["machine"], f"Mac{count - 1}")
        self.assertEqual(body["seq"], total_accepted)

    # --- restart and persistence ---

    def test_restart_keeps_sequence_and_records(self):
        h = self.start()
        a = make_record(table="projects", id="a", body={"v": 1})
        b = make_record(table="projects", id="b", body={"v": 1})
        h.request("POST", "/v1/push", body={"records": [a, b]})
        h.stop()
        h2 = self.start()
        c = make_record(table="projects", id="c", body={"v": 1})
        status, body = h2.request("POST", "/v1/push", body={"records": [c]})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 1, "ignored": 0, "seq": 3, "store": h2.store_id}),
        )
        status, body = h2.request("POST", "/v1/push", body={"records": [b]})
        self.assertEqual(
            (status, body),
            (200, {"accepted": 0, "ignored": 1, "seq": 3, "store": h2.store_id}),
        )
        status, body = h2.request("GET", "/v1/pull?since=0")
        self.assertEqual(
            body, {"records": [a, b, c], "seq": 3, "more": False, "store": h2.store_id}
        )
        status, body = h2.request("GET", "/v1/pull?since=2")
        self.assertEqual(
            body, {"records": [c], "seq": 3, "more": False, "store": h2.store_id}
        )

    def test_database_file_mode_is_600(self):
        with open(self.db, "wb"):
            pass
        os.chmod(self.db, 0o644)
        h = self.start()
        self.assertEqual(stat.S_IMODE(os.stat(self.db).st_mode), 0o600)
        h.request("POST", "/v1/push", body={"records": [make_record(id="e1")]})
        self.assertEqual(stat.S_IMODE(os.stat(self.db).st_mode), 0o600)
        for suffix in ("-wal", "-shm"):
            path = self.db + suffix
            if os.path.exists(path):
                self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)

    def test_store_id_returned_and_survives_restart(self):
        h = self.start()
        self.assertIsInstance(h.store_id, str)
        self.assertTrue(h.store_id)
        status, push = h.request("POST", "/v1/push", body={"records": []})
        self.assertEqual(push["store"], h.store_id)
        status, pull = h.request("GET", "/v1/pull")
        self.assertEqual(pull["store"], h.store_id)
        saved = h.store_id
        h.stop()
        h2 = self.start()
        self.assertEqual(h2.store_id, saved)
        status, push = h2.request("POST", "/v1/push", body={"records": []})
        self.assertEqual(push["store"], saved)
        status, pull = h2.request("GET", "/v1/pull")
        self.assertEqual(pull["store"], saved)

    def test_store_id_differs_between_databases(self):
        h1 = self.start()
        h2 = self.start(db_path=os.path.join(self.tmp.name, "other.db"))
        self.assertNotEqual(h1.store_id, h2.store_id)
        status, p1 = h1.request("POST", "/v1/push", body={"records": []})
        status, p2 = h2.request("POST", "/v1/push", body={"records": []})
        self.assertEqual(p1["store"], h1.store_id)
        self.assertEqual(p2["store"], h2.store_id)
        status, q1 = h1.request("GET", "/v1/pull")
        status, q2 = h2.request("GET", "/v1/pull")
        self.assertEqual(q1["store"], h1.store_id)
        self.assertEqual(q2["store"], h2.store_id)
        # Replacing the database file gives a new id.
        old_id = h1.store_id
        h1.stop()
        for suffix in ("", "-wal", "-shm"):
            try:
                os.remove(self.db + suffix)
            except FileNotFoundError:
                pass
        h1b = self.start()
        self.assertNotEqual(h1b.store_id, old_id)

    def test_store_id_added_to_existing_database_without_it(self):
        h = self.start()
        rec = make_record(table="projects", id="p1", body={"name": "p1"})
        status, push = h.request("POST", "/v1/push", body={"records": [rec]})
        self.assertEqual(push["store"], h.store_id)
        h.stop()
        conn = sqlite3.connect(self.db)
        try:
            conn.execute("DROP TABLE store_info")
            conn.commit()
            tables = {
                row[0]
                for row in conn.execute(
                    "SELECT name FROM sqlite_master WHERE type = 'table'"
                )
            }
            self.assertNotIn("store_info", tables)
        finally:
            conn.close()
        h2 = self.start()
        self.assertIsInstance(h2.store_id, str)
        self.assertTrue(h2.store_id)
        status, pull = h2.request("GET", "/v1/pull?since=0")
        self.assertEqual(pull["store"], h2.store_id)
        self.assertEqual(pull["records"], [rec])
        status, push = h2.request("POST", "/v1/push", body={"records": []})
        self.assertEqual(push["store"], h2.store_id)
        saved = h2.store_id
        h2.stop()
        h3 = self.start()
        self.assertEqual(h3.store_id, saved)
        status, pull = h3.request("GET", "/v1/pull")
        self.assertEqual(pull["store"], saved)
        conn = sqlite3.connect(self.db)
        try:
            rows = conn.execute("SELECT store_id FROM store_info").fetchall()
            self.assertEqual(rows, [(saved,)])
        finally:
            conn.close()

    # --- logging ---

    def test_logs_only_method_path_status(self):
        stream = io.StringIO()
        server_token = "SYNTH-CREDENTIAL-ACCEPTED-81C4E7"
        wrong_token = "SYNTH-CREDENTIAL-WRONG-5D2F90"
        basic_credential = "SYNTH-CREDENTIAL-BASIC-3A6B12"
        activity_project = "SYNTH-ACTIVITY-PROJECT-9F4A1C"
        activity_app = "SYNTH-ACTIVITY-APP-2E8D55"
        rejected_marker = "SYNTH-REJECTED-ACTIVITY-C7A3B8"
        h = self.start(token=server_token, log_stream=stream)
        secret_body = make_record(
            id="e1",
            body={
                "id": "e1",
                "kind": "commit",
                "start": "2026-12-22T21:37:00.000Z",
                "end": "2026-12-22T21:37:00.000Z",
                "project": activity_project,
                "machine": "StudioMac",
                "app": activity_app,
            },
        )
        status, accepted_reply = h.request(
            "POST", "/v1/push", body={"records": [secret_body]}
        )
        self.assertEqual(status, 200)
        self.assertEqual(accepted_reply["accepted"], 1)

        rejected_body = make_record(id="e2")
        rejected_body["body"]["title"] = rejected_marker
        status, rejected_reply = h.request(
            "POST", "/v1/push", body={"records": [rejected_body]}
        )
        self.assertEqual(status, 422)
        self.assertIsInstance(rejected_reply.get("error"), str)

        status, wrong_token_reply = h.request(
            "POST", "/v1/push", body={"records": []}, token=wrong_token
        )
        self.assertEqual(status, 401)
        self.assertIsInstance(wrong_token_reply, dict)
        self.assertIsInstance(wrong_token_reply.get("error"), str)
        status, basic_reply = h.request(
            "POST",
            "/v1/push",
            body={"records": []},
            token=None,
            headers={"Authorization": "Basic " + basic_credential},
        )
        self.assertEqual(status, 401)
        self.assertIsInstance(basic_reply, dict)
        self.assertIsInstance(basic_reply.get("error"), str)

        status, pull_reply = h.request("GET", "/v1/pull?since=0&limit=5")
        self.assertEqual(status, 200)
        self.assertEqual(pull_reply["records"], [secret_body])

        lines = [line for line in stream.getvalue().splitlines() if line]
        self.assertIn("POST /v1/push 200", lines)
        self.assertIn("POST /v1/push 422", lines)
        self.assertIn("POST /v1/push 401", lines)
        self.assertIn("GET /v1/pull 200", lines)
        hidden_values = (
            server_token,
            wrong_token,
            basic_credential,
            activity_project,
            activity_app,
            rejected_marker,
            "records",
        )
        text = stream.getvalue()
        for hidden in hidden_values:
            self.assertNotIn(hidden, text)
        for label, reply in (
            ("accepted", accepted_reply),
            ("rejected", rejected_reply),
            ("wrong token", wrong_token_reply),
            ("basic", basic_reply),
        ):
            response_text = json.dumps(reply)
            for hidden in hidden_values:
                with self.subTest(response=label, hidden=hidden):
                    self.assertNotIn(hidden, response_text)
        pull_response_text = json.dumps(pull_reply)
        for credential in (server_token, wrong_token, basic_credential):
            self.assertNotIn(credential, pull_response_text)
        for line in lines:
            self.assertRegex(line, r"^(GET|POST) /\S* \d{3}$")

    # --- CLI and options ---

    def test_token_resolution(self):
        token_file = os.path.join(self.tmp.name, "token")
        with open(token_file, "w", encoding="utf-8") as fh:
            fh.write("file-token\n")
        os.chmod(token_file, 0o600)
        self.assertEqual(
            hours_server.resolve_token({"HOURS_TOKEN": "env-token"}, token_file),
            "file-token",
        )
        os.chmod(token_file, 0o644)
        with self.assertRaises(ValueError):
            hours_server.resolve_token({"HOURS_TOKEN": "env-token"}, token_file)
        os.chmod(token_file, 0o600)
        self.assertEqual(
            hours_server.resolve_token({"HOURS_TOKEN": "env-token"}, None), "env-token"
        )
        with self.assertRaises(ValueError):
            hours_server.resolve_token({}, None)
        with self.assertRaises(ValueError):
            hours_server.resolve_token({"HOURS_TOKEN": "  "}, None)
        with self.assertRaises(OSError):
            hours_server.resolve_token({}, os.path.join(self.tmp.name, "missing"))
        self.assertRaises(
            ValueError, hours_server.make_server, "127.0.0.1", 0, self.db, ""
        )

    def test_loopback_host_detection(self):
        for host in ("127.0.0.1", "127.0.0.5", "::1", "localhost"):
            self.assertTrue(hours_server.is_loopback_host(host), host)
        for host in ("0.0.0.0", "::", "192.168.1.10", "example.com", ""):
            self.assertFalse(hours_server.is_loopback_host(host), host)
        with self.assertRaises(ValueError):
            hours_server.make_server("0.0.0.0", 0, self.db, "tok", allow_remote=False)

    def test_cli_refuses_missing_token_and_remote_host(self):
        script = os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "hours_server.py"
        )
        env = os.environ.copy()
        env.pop("HOURS_TOKEN", None)
        proc = subprocess.run(
            [sys.executable, script, "--db", self.db, "--port", "0"],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotEqual(proc.returncode, 0)
        proc = subprocess.run(
            [
                sys.executable,
                script,
                "--db",
                self.db,
                "--port",
                "0",
                "--token-file",
                os.path.join(self.tmp.name, "missing"),
            ],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotEqual(proc.returncode, 0)
        env["HOURS_TOKEN"] = "tok"
        proc = subprocess.run(
            [
                sys.executable,
                script,
                "--db",
                self.db,
                "--port",
                "0",
                "--host",
                "0.0.0.0",
            ],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertNotEqual(proc.returncode, 0)

    def test_cli_runs_with_token_file(self):
        script = os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "hours_server.py"
        )
        token_file = os.path.join(self.tmp.name, "token")
        with open(token_file, "w", encoding="utf-8") as fh:
            fh.write("cli-token\n")
        os.chmod(token_file, 0o600)
        env = os.environ.copy()
        env.pop("HOURS_TOKEN", None)
        port = free_port()
        proc = subprocess.Popen(
            [
                sys.executable,
                script,
                "--db",
                self.db,
                "--port",
                str(port),
                "--token-file",
                token_file,
            ],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        def stop_proc():
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5)
            if proc.stdout is not None:
                proc.stdout.close()
            if proc.stderr is not None:
                proc.stderr.close()

        self.addCleanup(stop_proc)
        deadline = time.monotonic() + 10
        ready = False
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                self.fail(f"server exited early with {proc.returncode}")
            try:
                conn = HTTPConnection("127.0.0.1", port, timeout=0.5)
                try:
                    conn.request("GET", "/v1/health")
                    resp = conn.getresponse()
                    resp.read()
                    if resp.status == 200:
                        ready = True
                        break
                finally:
                    conn.close()
            except OSError:
                time.sleep(0.02)
        self.assertTrue(ready, "server did not become ready")
        conn = HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            payload = json.dumps({"records": [make_record(id="e1")]}).encode("utf-8")
            conn.request(
                "POST",
                "/v1/push",
                body=payload,
                headers={"Authorization": "Bearer cli-token"},
            )
            resp = conn.getresponse()
            body = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(resp.status, 200)
            self.assertEqual(body["accepted"], 1)
            self.assertEqual(body["ignored"], 0)
            self.assertEqual(body["seq"], 1)
            self.assertIsInstance(body["store"], str)
            self.assertTrue(body["store"])
            conn.close()
            conn = HTTPConnection("127.0.0.1", port, timeout=5)
            conn.request("GET", "/v1/pull", headers={"Authorization": "Bearer wrong"})
            resp = conn.getresponse()
            resp.read()
            self.assertEqual(resp.status, 401)
        finally:
            conn.close()


if __name__ == "__main__":
    unittest.main()
