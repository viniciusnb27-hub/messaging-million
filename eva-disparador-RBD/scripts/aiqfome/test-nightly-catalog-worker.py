#!/usr/bin/env python3
"""Offline behavior tests: every source request uses an injected fake transport."""
import datetime as dt
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location("nightly", Path(__file__).with_name("nightly-catalog-worker.py"))
n = importlib.util.module_from_spec(spec)
spec.loader.exec_module(n)
CITY = "https://aiqfome.com/restaurantes/paranavai-PR"
STORE = "https://aiqfome.com/PR/paranavai/loja"


class FakeClock:
    def __init__(self, date="2026-09-07T00:00:00-03:00"):
        self.value = dt.datetime.fromisoformat(date).timestamp()
        self.mono = 0

    def now(self):
        return self.value

    def monotonic(self):
        return self.mono

    def sleep(self, seconds):
        self.value += seconds
        self.mono += seconds


def response(body=b"", code=200, **kwargs):
    return {"code": code, "body": body, "content_type": "text/html", **kwargs}


def pages():
    return {
        n.DIRECTORY: response(b'<a href="/restaurantes/paranavai-PR">Paranavai</a>'),
        CITY: response(b'<script>restaurantes={"1":{"id":123,"slug":"loja"}};</script><script>secoes={"abertos":[123],"fechados":[]};</script><a href="/PR/paranavai/loja">Loja</a>'),
        STORE: response(b'<script>const restaurantenovo={"id":123,"slug":"loja","nome":"Loja","cidade":{"slug":"paranavai"},"aberto":true};</script>'),
    }


class FakeTransport:
    def __init__(self, clock, values=None):
        self.clock, self.values = clock, values or pages()
        self.calls = []

    def fetch(self, url, timeout):
        self.calls.append((url, self.clock.now(), timeout))
        value = self.values[url]
        return value.pop(0) if isinstance(value, list) else value


class NightlyTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="nightly-offline-test-")
        self.clock = FakeClock()
        self.transport = FakeTransport(self.clock)
        self.worker = n.Worker(self.directory.name, self.transport, self.clock)

    def tearDown(self):
        self.worker.close()
        self.directory.cleanup()

    def claim(self):
        day, end, _ = n.window(self.clock.now())
        return self.worker.claim(day, end, self.clock.monotonic() + end - self.clock.now())

    def test_full_pipeline_and_minimum_interval(self):
        report = self.worker.run()
        self.assertEqual(report["status"], "QUEUE_DRAINED")
        self.assertEqual([item[0] for item in self.transport.calls], [n.DIRECTORY, CITY, STORE])
        self.assertTrue(all(right[1] - left[1] >= 5 for left, right in zip(self.transport.calls, self.transport.calls[1:])))
        self.assertEqual(report["outbox"], {"pending": 1})
        payload = json.loads(self.worker.db.execute("SELECT payload FROM outbox").fetchone()[0])
        self.assertEqual(payload["observations"][0]["city"]["source_key"], "paranavai-pr")
        self.assertEqual(payload["observations"][0]["source_status"], "OPEN")

    def test_outside_window_and_last_minute_reservation(self):
        self.clock.value = dt.datetime.fromisoformat("2026-09-07T06:00:00-03:00").timestamp()
        self.assertEqual(self.worker.run()["status"], "OUTSIDE_WINDOW")
        self.assertFalse(self.transport.calls)
        self.clock.value -= 49
        self.assertEqual(self.worker.run()["status"], "TIME_WINDOW_ENDED")
        self.assertFalse(self.transport.calls)

    def test_requests_stop_before_six_and_pending_carryover(self):
        self.clock.value = dt.datetime.fromisoformat("2026-09-07T05:59:00-03:00").timestamp()
        report = self.worker.run()
        self.assertEqual(len(self.transport.calls), 2)
        self.assertEqual(report["jobs"].get("pending"), 1)
        self.clock.value = dt.datetime.fromisoformat("2026-09-08T00:00:00-03:00").timestamp()
        self.worker.run()
        self.assertTrue(any(item[0] == STORE for item in self.transport.calls))

    def test_budget_counts_failed_attempts_and_survives_restart(self):
        self.worker.plan()
        self.worker.db.execute("UPDATE cycles SET requests=3599")
        self.transport.values[n.DIRECTORY] = response(code=500)
        self.assertEqual(self.worker.run()["status"], "REQUEST_BUDGET_REACHED")
        self.worker.close()
        self.worker = n.Worker(self.directory.name, self.transport, self.clock)
        self.worker.run()
        self.assertEqual(len(self.transport.calls), 1)

    def test_429_cooldown_survives_restart_and_headers(self):
        self.worker.plan()
        job = self.claim()
        self.worker.complete(job, "2026-09-07", response(code=429, headers="Retry-After: 300"), n.stamp(self.clock.now()))
        self.worker.close()
        self.worker = n.Worker(self.directory.name, self.transport, self.clock)
        self.clock.sleep(299)
        self.assertIsNone(self.claim())
        self.clock.sleep(1)
        self.assertIsNotNone(self.claim())
        future = dt.datetime.fromtimestamp(self.clock.now() + 600, dt.timezone.utc)
        self.assertEqual(n.retry_delay("Retry-After: " + n.email.utils.format_datetime(future), self.clock.now()), 600)

    def test_404_never_blindly_requeued_next_day(self):
        self.transport.values[n.DIRECTORY] = response(code=404)
        self.worker.run()
        self.clock.sleep(86400)
        self.worker.run()
        self.assertEqual(len(self.transport.calls), 1)
        self.assertEqual(self.worker.report()["jobs"], {"unavailable": 1})

    def test_403_opens_persistent_circuit(self):
        self.transport.values[n.DIRECTORY] = response(code=403)
        self.assertEqual(self.worker.run()["status"], "CIRCUIT_OPEN")
        self.clock.sleep(86400)
        self.assertEqual(self.worker.run()["status"], "CIRCUIT_OPEN")
        self.assertEqual(len(self.transport.calls), 1)

    def test_concurrent_lock_and_lease_fencing(self):
        other = n.Worker(self.directory.name, self.transport, self.clock)
        try:
            with self.worker.lock():
                with self.assertRaises(BlockingIOError):
                    other.run()
            self.worker.plan()
            first = self.claim()
            self.assertIsNone(other.claim("2026-09-07", self.clock.now() + 1000, 1000))
            self.clock.sleep(51)
            second = self.claim()
            self.assertNotEqual(first["token"], second["token"])
            with self.assertRaisesRegex(ValueError, "stale_lease"):
                self.worker.complete(first, "2026-09-07", response(code=500), n.stamp(self.clock.now()))
        finally:
            other.close()

    def test_versions_append_and_confirmed_outbox_only(self):
        self.worker.run()
        prior = {path.name: path.read_bytes() for path in (Path(self.directory.name) / "snapshots").iterdir()}
        self.clock.sleep(86400)
        self.worker.run()
        self.assertEqual(len(list((Path(self.directory.name) / "snapshots").iterdir())), 6)
        for name, content in prior.items():
            self.assertEqual((Path(self.directory.name) / "snapshots" / name).read_bytes(), content)
        self.assertEqual(self.worker.deliver(lambda payload, **_: {"accepted": True, "receipt_id": "wrong"}), 0)
        self.assertEqual(self.worker.report()["outbox"], {"pending": 2})
        self.clock.sleep(61)
        self.assertEqual(self.worker.deliver(lambda payload, **_: {"accepted": True, "receipt_id": payload["receipt_id"]}), 2)
        self.assertEqual(self.worker.report()["outbox"], {"acknowledged": 2})

    def test_delivery_uncertainty_reuses_exact_payload(self):
        self.worker.run()
        seen = []
        def failed(payload, **_):
            seen.append(n.canonical(payload))
            raise TimeoutError()
        self.worker.deliver(failed)
        self.worker.close()
        self.worker = n.Worker(self.directory.name, self.transport, self.clock)
        self.clock.sleep(61)
        def acknowledged(payload, **_):
            seen.append(n.canonical(payload))
            return {"accepted": True, "receipt_id": payload["receipt_id"]}
        self.assertEqual(self.worker.deliver(acknowledged), 1)
        self.assertEqual(seen[0], seen[1])

    def test_new_store_precedes_known_city_and_refresh(self):
        day = self.worker.plan()
        self.worker.db.execute("UPDATE jobs SET status='succeeded'")
        metadata = n.store_metadata(STORE, n.city_metadata(CITY), "123")
        with self.worker.transaction():
            self.worker.enqueue("store", STORE, metadata, day)
            self.worker.enqueue("city", CITY, n.city_metadata(CITY), day)
        # Known-city scan, not first-time city discovery.
        self.worker.db.execute("UPDATE jobs SET priority=15 WHERE url=?", (CITY,))
        self.worker.db.execute("UPDATE cycles SET requests=1")
        self.assertEqual(self.claim()["url"], STORE)

    def test_ambiguous_identity_and_redirect_are_review_only(self):
        self.transport.values[STORE] = response(pages()[STORE]["body"].replace(b'"id":123', b'"id":999'))
        self.worker.run()
        self.assertEqual(self.worker.report()["outbox"], {})
        self.assertEqual(self.worker.report()["jobs"].get("review"), 1)
        self.assertEqual(n.classify(response(code=302), self.clock.now())[0], "review")

    def test_source_and_bridge_default_disabled(self):
        with self.assertRaisesRegex(ValueError, "public_source_disabled"):
            n.CurlTransport().fetch(n.DIRECTORY, 1)
        with self.assertRaisesRegex(ValueError, "bridge_disabled"):
            n.BridgeSender("http://localhost/functions/v1/aiqfome-catalog-sync", "fake")

    def test_integrated_delivery_shares_window_budget_and_spacing(self):
        calls = []
        def sender(payload, timeout):
            calls.append((self.clock.now(), timeout))
            return {"accepted": True, "receipt_id": payload["receipt_id"]}
        report = self.worker.run(sender)
        self.assertEqual(report["outbox"], {"acknowledged": 1})
        self.assertEqual(self.worker.db.execute("SELECT requests FROM cycles").fetchone()[0], 4)
        self.assertGreaterEqual(calls[0][0] - self.transport.calls[-1][1], 5)
        self.clock.value = dt.datetime.fromisoformat("2026-09-07T06:00:00-03:00").timestamp()
        self.assertEqual(self.worker.deliver(sender), 0)

    def test_real_capture_format_has_numeric_status_without_open_assumption(self):
        # Structural fixture from preserved open snapshot: real assignment is
        # const restaurantenovo and status is numeric 2, with cidade.slug.
        body = b'<script type="text/javascript">\nconst restaurantenovo = {"id":143887,"slug":"mac-burguer","nome":"Mac Burguer","status":2,"cidade":{"slug":"paranavai"}};</script>'
        url = "https://aiqfome.com/PR/paranavai/mac-burguer"
        _, observations = n.parse_page("store", url, n.store_metadata(url, n.city_metadata(CITY), "143887"), body, n.stamp(self.clock.now()))
        self.assertEqual(observations[0]["source_status"], "UNKNOWN")

    def test_existing_collector_state_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, "jobs.sqlite3").touch()
            with self.assertRaisesRegex(ValueError, "historical_collector"):
                n.Worker(folder)

    def test_bridge_sender_uses_exact_body_no_redirect_proxy(self):
        secret = "offline-secret-for-contract-test-32"
        sender = n.BridgeSender("http://127.0.0.1:54321/functions/v1/aiqfome-catalog-sync", secret, True)
        payload = {"receipt_id": "abc", "observations": []}
        def exchange(command, **kwargs):
            request_path = command[command.index("--data-binary") + 1][1:]
            self.assertEqual(Path(request_path).read_bytes(), n.canonical(payload).encode())
            self.assertEqual(Path(request_path).stat().st_mode & 0o777, 0o600)
            self.assertNotIn(secret, " ".join(command))
            self.assertIn(secret.encode(), kwargs["input"])
            self.assertEqual(kwargs["timeout"], 3)
            self.assertEqual(command[command.index("--max-time") + 1], "3")
            Path(command[command.index("-o") + 1]).write_bytes(b'{"receipt_id":"abc","accepted":true}')
            return n.subprocess.CompletedProcess(command, 0, b"200")
        with mock.patch.object(n.subprocess, "run", side_effect=exchange):
            self.assertTrue(sender(payload, timeout=3)["accepted"])

    def test_bridge_slow_response_is_killed_on_total_deadline(self):
        sender = n.BridgeSender("http://127.0.0.1:54321/functions/v1/aiqfome-catalog-sync", "offline-secret-for-contract-test-32", True)
        with mock.patch.object(n.subprocess, "run", side_effect=n.subprocess.TimeoutExpired("curl", 3)):
            with self.assertRaisesRegex(TimeoutError, "deadline"):
                sender({"receipt_id": "abc"}, timeout=3)


if __name__ == "__main__":
    unittest.main()
