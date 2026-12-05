#!/usr/bin/env python3
"""Offline tests for the real-page parsers, phone capture and city selection.

Fixtures in scripts/aiqfome/fixtures are trimmed copies of public pages captured on
2026-11-09 (menu and other bulk removed; the store phones are replaced by fake numbers).
"""
import datetime as dt
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).parent
spec = importlib.util.spec_from_file_location("nightly", HERE / "nightly-catalog-worker.py")
n = importlib.util.module_from_spec(spec)
spec.loader.exec_module(n)
FIXTURES = HERE / "fixtures"
MARINGA = "https://aiqfome.com/restaurantes/maringa-PR"
CURITIBA = "https://aiqfome.com/restaurantes/curitiba-PR"
STORE = "https://aiqfome.com/PR/maringa/karingas"


def fixture(name):
    return (FIXTURES / name).read_bytes()


class Clock:
    def __init__(self):
        self.value = dt.datetime.fromisoformat("2026-11-10T00:00:00-03:00").timestamp()
        self.mono = 0

    def now(self):
        return self.value

    def monotonic(self):
        return self.mono

    def sleep(self, seconds):
        self.value += seconds
        self.mono += seconds


class Transport:
    def __init__(self, pages):
        self.pages, self.calls = pages, []

    def fetch(self, url, timeout):
        self.calls.append(url)
        return {"code": 200, "content_type": "text/html; charset=utf8", "body": self.pages[url]}


class ParserTests(unittest.TestCase):
    def test_directory_lists_cities_and_has_no_curitiba(self):
        children, _ = n.parse_page("directory", n.DIRECTORY, {}, fixture("directory-sample.html"), "x")
        self.assertEqual(len(children), 6)
        self.assertTrue(all(kind == "city" for kind, _, _ in children))
        self.assertFalse(any("curitiba" in url for _, url, _ in children))

    def test_city_page_with_repeated_assignment_and_relative_links(self):
        children, _ = n.parse_page("city", MARINGA, {}, fixture("city-maringa-pr.html"), "x")
        self.assertEqual([url.rsplit("/", 1)[1] for _, url, _ in children],
                         ["brasileirinho-delivery", "caipira-in-box-maringa", "karingas"])
        self.assertEqual({meta["source_store_id"] for _, _, meta in children}, {"1933", "27170", "39006"})

    def test_repeated_assignment_must_be_identical(self):
        html = '<script>restaurantes={"1":{"id":1,"slug":"a"}};</script><script>restaurantes={"2":{"id":2,"slug":"b"}};</script>'
        with self.assertRaisesRegex(ValueError, "missing_or_ambiguous_restaurantes"):
            n.assigned(html, "restaurantes")
        same = '<script>restaurantes={"1":{"id":1}};</script><script>restaurantes={"1":{"id":1}};</script>'
        self.assertEqual(n.assigned(same, "restaurantes"), {"1": {"id": 1}})

    def test_empty_city_is_review_not_crash(self):
        with self.assertRaisesRegex(ValueError, "empty_or_unrecognized_city"):
            n.parse_page("city", CURITIBA, {}, fixture("city-curitiba-pr-empty.html"), "x")

    def test_store_page_captures_phones_address_activity_and_raw_status(self):
        meta = n.store_metadata(STORE, n.city_metadata(MARINGA), "39006")
        children, observations = n.parse_page("store", STORE, meta, fixture("store-maringa-karingas.html"),
                                              "2026-11-10T03:00:00+00:00")
        self.assertEqual(children, [])
        item = observations[0]
        self.assertEqual(item["source_store_id"], "39006")
        self.assertEqual(item["source_status"], "UNKNOWN")  # numeric status has no proven meaning
        self.assertEqual(item["raw_status"], "status=2")
        self.assertEqual(item["contacts"]["phones"], [
            {"raw": "(44) 3000-0001", "e164": "554430000001", "kind": "LANDLINE"},
            {"raw": "(44) 9-9999-0002", "e164": "5544999990002", "kind": "MOBILE"}])
        self.assertEqual(item["contacts"]["activity"], "água e gás")
        self.assertEqual(item["contacts"]["address"]["neighborhood"], "Pq. Res. Quebec")
        self.assertNotIn("cnpj", json.dumps(item))

    def test_phone_normalisation(self):
        phones = n.extract_phones({"telefones": "(44) 9 9880-7966, 44 3263-0676;(44)99880-7966",
                                   "celulares": "+55 41 98888-7777", "virtual_telefones": "0800 123 4567, 123, (00) 99999-9999"})
        self.assertEqual([(p["e164"], p["kind"]) for p in phones], [
            ("5544998807966", "MOBILE"), ("554432630676", "LANDLINE"), ("5541988887777", "MOBILE")])
        self.assertEqual(n.extract_phones({"telefones": None, "celulares": 5}), [])
        many = ",".join("(44) 99999-%04d" % i for i in range(9))
        self.assertEqual(len(n.extract_phones({"telefones": many})), n.MAX_PHONES)

    def test_store_without_phones_still_valid(self):
        body = (b'<script>const restaurantenovo={"id":9,"slug":"loja","nome":"Loja","status":0,'
                b'"cidade":{"slug":"maringa"}};</script>')
        meta = n.store_metadata("https://aiqfome.com/PR/maringa/loja", n.city_metadata(MARINGA), "9")
        _, observations = n.parse_page("store", "https://aiqfome.com/PR/maringa/loja", meta, body, "x")
        self.assertEqual(observations[0]["contacts"], {"phones": [], "activity": None, "address": None})


class CityConfigTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="nightly-cities-")
        self.workers = []

    def tearDown(self):
        for worker in self.workers:
            worker.close()
        self.directory.cleanup()

    def worker(self, transport=None, **kwargs):
        worker = n.Worker(self.directory.name, transport, Clock(), canary=True, **kwargs)
        self.workers.append(worker)
        return worker

    def test_city_keys_are_canonical(self):
        self.assertEqual(n.city_url("maringa-pr"), MARINGA)
        self.assertEqual(n.city_url("curitiba-PR"), CURITIBA)
        self.assertEqual(n.city_url(MARINGA), MARINGA)
        for bad in ("curitiba", "http://x", "../x-PR", "a b-PR"):
            with self.assertRaises(ValueError):
                n.city_url(bad)

    def test_limits_follow_the_chosen_cities(self):
        worker = self.worker(cities=["curitiba-PR"], max_stores=300)
        self.assertEqual((worker.max_cities, worker.max_stores), (1, 300))
        self.assertEqual(worker.cities, (CURITIBA,))

    def test_invalid_scope_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "max_stores_requires_cities"):
            self.worker(max_stores=50)
        with self.assertRaisesRegex(ValueError, "invalid_max_stores"):
            self.worker(cities=["maringa-PR"], max_stores=n.HARD_MAX_STORES_PER_CITY + 1)
        with self.assertRaisesRegex(ValueError, "too_many_cities"):
            self.worker(cities=["a%d-PR" % i for i in range(n.HARD_MAX_CITIES + 1)])

    def test_chosen_city_is_fetched_directly_and_directory_is_skipped(self):
        pages = {MARINGA: fixture("city-maringa-pr.html"), CURITIBA: fixture("city-curitiba-pr-empty.html"),
                 STORE: fixture("store-maringa-karingas.html")}
        for slug in ("brasileirinho-delivery", "caipira-in-box-maringa"):
            pages["https://aiqfome.com/PR/maringa/" + slug] = fixture("store-maringa-karingas.html")
        transport = Transport(pages)
        worker = self.worker(transport, cities=["maringa-PR"], max_stores=2)
        worker.plan()
        day = worker.plan()
        job = worker.claim(day, worker.clock.now() + 3600, worker.clock.monotonic() + 3600)
        self.assertEqual(job["url"], MARINGA)
        worker.complete(job, day, transport.fetch(MARINGA, 45), "2026-11-10T03:00:00+00:00")
        stores = worker.db.execute("SELECT url FROM resources WHERE kind='store'").fetchall()
        self.assertEqual(len(stores), 2)  # capped by --max-stores-per-city
        self.assertEqual(worker.report()["canary_resources"]["city_allowlist"], [MARINGA])
        self.assertNotIn(n.DIRECTORY, transport.calls)

    def test_scope_above_canary_requires_full_scope_ack(self):
        self.assertFalse(n.exceeds_canary_scope([], None))
        self.assertFalse(n.exceeds_canary_scope(["maringa-PR", "londrina-PR"], 20))
        self.assertFalse(n.exceeds_canary_scope(["maringa-PR"], 40))
        self.assertTrue(n.exceeds_canary_scope(["maringa-PR"], 41))
        self.assertTrue(n.exceeds_canary_scope(["maringa-PR", "londrina-PR"], 21))
        base = [sys.executable, str(HERE / "nightly-catalog-worker.py"), "run", "--state", self.directory.name,
                "--enable-public-source", "--enable-bridge", "--canary", "--city", "maringa-PR", "--max-stores-per-city", "200"]
        env = {**os.environ, "AIQFOME_NIGHTLY_SOURCE_ACK": "PUBLIC_NIGHTLY_COLLECTION_APPROVED",
               "AIQFOME_NIGHTLY_BRIDGE_ACK": "ADDITIVE_CATALOG_DELIVERY_APPROVED",
               "AIQFOME_NIGHTLY_BRIDGE_URL": "http://127.0.0.1/functions/v1/aiqfome-catalog-sync",
               "AIQFOME_CATALOG_SYNC_SECRET": "x" * 40}
        env.pop("AIQFOME_NIGHTLY_FULL_SCOPE_ACK", None)
        result = subprocess.run(base, env=env, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 2)
        self.assertIn("AIQFOME_NIGHTLY_FULL_SCOPE_ACK", result.stderr)

    def test_city_without_stores_is_held_for_review(self):
        transport = Transport({CURITIBA: fixture("city-curitiba-pr-empty.html")})
        worker = self.worker(transport, cities=["curitiba-PR"])
        day = worker.plan()
        job = worker.claim(day, worker.clock.now() + 3600, worker.clock.monotonic() + 3600)
        worker.complete(job, day, transport.fetch(CURITIBA, 45), "2026-11-10T03:00:00+00:00")
        row = worker.db.execute("SELECT hold FROM resources WHERE url=?", (CURITIBA,)).fetchone()
        self.assertEqual(row[0], "empty_or_unrecognized_city")


if __name__ == "__main__":
    unittest.main()
