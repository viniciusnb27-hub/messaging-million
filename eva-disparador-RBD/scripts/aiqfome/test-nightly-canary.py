#!/usr/bin/env python3
"""Offline regression tests for canary scope and endpoint boundaries."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("nightly", Path(__file__).with_name("nightly-catalog-worker.py"))
n = importlib.util.module_from_spec(spec)
spec.loader.exec_module(n)

SECRET = "offline-canary-test-secret-0123456789"


class CanaryTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="nightly-canary-test-")
        self.worker = n.Worker(self.directory.name, transport=object(), canary=True)

    def tearDown(self):
        if self.worker is not None:
            self.worker.close()
        self.directory.cleanup()

    def add_city(self, slug):
        url = f"https://aiqfome.com/restaurantes/{slug}-PR"
        return url, n.city_metadata(url)

    def add_store(self, city, slug):
        url = f"https://aiqfome.com/PR/{city['source_key'].split('-')[0]}/{slug}"
        return url, n.store_metadata(url, city)

    def test_discovery_caps_cumulative_scope_at_two_cities_twenty_stores_each(self):
        day = "2026-09-07"
        first_url, first = self.add_city("paranavai")
        second_url, second = self.add_city("maringa")
        third_url, third = self.add_city("londrina")
        with self.worker.transaction():
            self.worker.enqueue("city", first_url, first, day)
            self.worker.enqueue("city", second_url, second, day)
            self.worker.enqueue("city", third_url, third, day)
            for index in range(21):
                url, metadata = self.add_store(first, f"store-{index}")
                self.worker.enqueue("store", url, metadata, day)
            for index in range(21):
                url, metadata = self.add_store(second, f"store-{index}")
                self.worker.enqueue("store", url, metadata, day)
        report = self.worker.report()
        self.assertEqual(report["source_scope"], "canary")
        self.assertEqual(report["canary_resources"], {
            "max_cities": 2, "max_stores_per_city": 20, "cities": 2,
            "stores_by_city": {first["source_key"]: 20, second["source_key"]: 20},
        })
        self.assertEqual(self.worker.db.execute("SELECT count(*) FROM resources WHERE kind='city'").fetchone()[0], 2)
        self.assertEqual(self.worker.db.execute("SELECT count(*) FROM resources WHERE kind='store'").fetchone()[0], 40)

    def test_persisted_over_limit_canary_state_is_rejected(self):
        first_url, first = self.add_city("paranavai")
        with self.worker.transaction():
            self.worker.enqueue("city", first_url, first, "2026-09-07")
            for index in range(21):
                url, metadata = self.add_store(first, f"store-{index}")
                self.worker.db.execute(
                    "INSERT INTO resources(url,kind,metadata,first_seen) VALUES(?,?,?,?)",
                    (url, "store", n.canonical(metadata), 0),
                )
        self.worker.close()
        self.worker = None
        with self.assertRaisesRegex(ValueError, "canary_store_limit_exceeded"):
            n.Worker(self.directory.name, transport=object(), canary=True)

    def test_full_scope_requires_explicit_canary_promotion(self):
        self.worker.close()
        self.worker = None
        with self.assertRaisesRegex(ValueError, "source_scope_promotion_required"):
            n.Worker(self.directory.name, transport=object(), canary=False)
        promoted = n.Worker(self.directory.name, transport=object(), canary=False, promote_canary=True)
        try:
            self.assertEqual(promoted.get("source_scope"), "full")
        finally:
            promoted.close()

    def test_full_scope_cannot_be_demoted_to_canary(self):
        self.worker.close()
        self.worker = None
        full = n.Worker(self.directory.name, transport=object(), canary=False, promote_canary=True)
        full.close()
        with self.assertRaisesRegex(ValueError, "source_scope_promotion_required"):
            n.Worker(self.directory.name, transport=object(), canary=True)


class EndpointBoundaryTests(unittest.TestCase):
    EVA = f"https://{n.EVA_SUPABASE_HOST}{n.CATALOG_INGEST_PATH}"
    LOCAL = f"http://127.0.0.1:54321{n.CATALOG_INGEST_PATH}"

    def test_only_exact_eva_endpoint_and_loopback_lab_endpoint_are_accepted(self):
        for endpoint in (self.EVA, self.LOCAL, f"http://localhost{n.CATALOG_INGEST_PATH}"):
            with self.subTest(endpoint=endpoint):
                sender = n.BridgeSender(endpoint, SECRET, enabled=True)
                self.assertEqual(sender.endpoint, endpoint)

    def test_external_hosts_paths_ports_and_url_extras_are_rejected(self):
        rejected = (
            "https://attacker.example" + n.CATALOG_INGEST_PATH,
            f"https://{n.EVA_SUPABASE_HOST}:8443{n.CATALOG_INGEST_PATH}",
            f"https://user@{n.EVA_SUPABASE_HOST}{n.CATALOG_INGEST_PATH}",
            self.EVA + "?redirect=https://attacker.example",
            self.EVA + "#fragment",
            self.EVA + "/extra",
            "http://attacker.example" + n.CATALOG_INGEST_PATH,
        )
        for endpoint in rejected:
            with self.subTest(endpoint=endpoint):
                with self.assertRaisesRegex(ValueError, "bridge_disabled_or_invalid_endpoint"):
                    n.BridgeSender(endpoint, SECRET, enabled=True)

    def test_bridge_requires_explicit_enable_and_valid_secret(self):
        with self.assertRaisesRegex(ValueError, "bridge_disabled_or_invalid_endpoint"):
            n.BridgeSender(self.EVA, SECRET, enabled=False)
        for secret in ("short", " " + SECRET, SECRET + " ", SECRET + "\n"):
            with self.subTest(secret=repr(secret)):
                with self.assertRaisesRegex(ValueError, "bridge_disabled_or_invalid_endpoint"):
                    n.BridgeSender(self.EVA, secret, enabled=True)

    def test_source_transport_rejects_non_catalog_endpoints_without_network(self):
        transport = n.CurlTransport(enabled=True)
        for url in (
            "https://example.com/", "http://aiqfome.com/cidades", "https://aiqfome.com/cidades/",
        ):
            with self.subTest(url=url):
                with self.assertRaisesRegex(ValueError, "source_url_not_allowed"):
                    transport.fetch(url, timeout=1)


if __name__ == "__main__":
    unittest.main()
