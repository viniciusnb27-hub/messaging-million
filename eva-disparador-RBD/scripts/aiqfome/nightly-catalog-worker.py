#!/usr/bin/env python3
"""Disabled-by-default, single-stream nightly public catalog worker.

SQLite is the scheduling authority. The independent outbox never acknowledges
delivery without an exact receipt from the internal EVA catalog bridge.
Only Python's standard library is required. No network runs on import or init.
"""
import argparse
import contextlib
import datetime as dt
import email.utils
import gzip
import hashlib
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import tempfile
import time
import urllib.parse
import uuid
from zoneinfo import ZoneInfo

try:  # Linux/macOS only; the lock is a no-op where fcntl is missing (local tests on Windows).
    import fcntl
except ImportError:  # pragma: no cover
    fcntl = None

VERSION = "aiqfome-nightly-v1"
TZ = ZoneInfo("America/Sao_Paulo")
DIRECTORY = "https://aiqfome.com/cidades"
CITY = re.compile(r"https://aiqfome\.com/restaurantes/([a-z0-9-]+)-([A-Z]{2})\Z")
STORE = re.compile(r"https://aiqfome\.com/([A-Z]{2})/([a-z0-9-]+)/([a-z0-9-]+)\Z")
EVA_SUPABASE_HOST = "cuzhggjtfamlhdvbzafj.supabase.co"
CATALOG_INGEST_PATH = "/functions/v1/aiqfome-catalog-sync"
CANARY_MAX_CITIES = 2
CANARY_MAX_STORES_PER_CITY = 20
HARD_MAX_STORES_PER_CITY = 2000
HARD_MAX_CITIES = 10
MAX_BYTES = 12 * 1024 * 1024
INTERVAL = 5
BUDGET = 3600
TIMEOUT = 45
MARGIN = 5
MAX_ATTEMPTS = 3


def canonical(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def stamp(timestamp):
    return dt.datetime.fromtimestamp(timestamp, dt.timezone.utc).isoformat()


def window(timestamp):
    local = dt.datetime.fromtimestamp(timestamp, TZ)
    end = local.replace(hour=6, minute=0, second=0, microsecond=0)
    return local.date().isoformat(), end.timestamp(), local.hour < 6


class Clock:
    now = staticmethod(time.time)
    monotonic = staticmethod(time.monotonic)
    sleep = staticmethod(time.sleep)


class Links(HTMLParser):
    def __init__(self, html):
        super().__init__(convert_charrefs=True)
        self.urls = set()
        self.feed(html)

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            for key, value in attrs:
                if key == "href" and value:
                    self.urls.add("https://aiqfome.com" + value if value.startswith("/") else value)


def assigned(html, name):
    matches = list(re.finditer(r"(?:^|[;\n>])\s*(?:(?:const|var|let)\s+)?" + name + r"\s*=\s*", html))
    if not matches:
        raise ValueError("missing_or_ambiguous_" + name)
    # The site may repeat an assignment (the city page does); repeats must be identical.
    values = [json.JSONDecoder().raw_decode(html[match.end():])[0] for match in matches]
    if any(candidate != values[0] for candidate in values[1:]):
        raise ValueError("missing_or_ambiguous_" + name)
    value = values[0]
    if value == []:  # city without stores: the site serves an empty list, not an object
        return {}
    if not isinstance(value, dict):
        raise ValueError("invalid_" + name)
    return value


PHONE_FIELDS = ("telefones", "celulares", "telefones_celulares", "virtual_telefones")
MAX_PHONES = 5


def extract_phones(payload):
    """Public store phones from the page payload. Never invents or guesses numbers.

    Brazilian numbers: DDD (11-99) plus 8 digits (landline) or 9 digits starting
    with 9 (mobile). Only mobiles are WhatsApp candidates; that is not a proof
    that the number has WhatsApp.
    """
    phones, seen = [], set()
    for field in PHONE_FIELDS:
        value = payload.get(field)
        if not isinstance(value, str):
            continue
        for raw in re.split(r"[,;/|]", value):
            digits = re.sub(r"\D", "", raw)
            if digits.startswith("55") and len(digits) in (12, 13):
                digits = digits[2:]
            if len(digits) not in (10, 11) or int(digits[:2]) < 11:
                continue
            mobile = len(digits) == 11 and digits[2] == "9"
            if len(digits) == 11 and not mobile or len(digits) == 10 and digits[2] not in "2345":
                continue
            e164 = "55" + digits
            if e164 in seen:
                continue
            seen.add(e164)
            phones.append({"raw": " ".join(raw.split())[:40], "e164": e164,
                           "kind": "MOBILE" if mobile else "LANDLINE"})
    return phones[:MAX_PHONES]


def short_text(value, limit):
    return " ".join(value.split())[:limit] if isinstance(value, str) and value.strip() else None


def extract_contacts(payload):
    activity = payload.get("activity")
    address = {"street": short_text(payload.get("logradouro"), 160), "number": short_text(payload.get("numero"), 20),
               "neighborhood": short_text(payload.get("bairro_nome"), 120),
               "postal_code": short_text(payload.get("cep"), 20)}
    return {"phones": extract_phones(payload),
            "activity": short_text(activity.get("name"), 180) if isinstance(activity, dict) else None,
            "address": address if any(address.values()) else None}


def city_metadata(url):
    match = CITY.fullmatch(url)
    if not match:
        raise ValueError("invalid_city_url")
    slug, state = match.groups()
    return {"source_key": slug + "-" + state.lower(), "source_url": url,
            "display_name": slug.replace("-", " ").title() + " / " + state}


def exceeds_canary_scope(cities, max_stores):
    """True when the chosen cities x stores-per-city go beyond the 2 x 20 canary."""
    if not max_stores:
        return False
    return max(len(cities), 1) * max_stores > CANARY_MAX_CITIES * CANARY_MAX_STORES_PER_CITY


def city_url(value):
    """"maringa-PR", "Maringá-pr" style keys or full city URLs -> canonical city URL."""
    text = str(value).strip()
    if CITY.fullmatch(text):
        return text
    match = re.fullmatch(r"([a-z0-9-]+)-([A-Za-z]{2})", text)
    if not match:
        raise ValueError("invalid_city_key")
    return "https://aiqfome.com/restaurantes/" + match[1] + "-" + match[2].upper()


def store_metadata(url, city, source_id=None):
    match = STORE.fullmatch(url)
    city_match = CITY.fullmatch(city["source_url"])
    if not match or not city_match or match.groups()[:2] != (city_match[2], city_match[1]):
        raise ValueError("store_city_identity_mismatch")
    if source_id is not None and not re.fullmatch(r"[1-9][0-9]*", str(source_id)):
        raise ValueError("invalid_source_id")
    return {"city": city, "source_store_id": str(source_id) if source_id is not None else None}


def parse_page(kind, url, metadata, body, observed_at):
    if not 0 < len(body) <= MAX_BYTES:
        raise ValueError("invalid_body_size")
    html = body.decode("utf-8")
    if kind == "directory":
        cities = sorted(value for value in Links(html).urls if CITY.fullmatch(value))
        if not cities:
            raise ValueError("empty_or_unrecognized_directory")
        return [("city", value, city_metadata(value)) for value in cities], []
    if kind == "city":
        city = city_metadata(url)
        restaurants = assigned(html, "restaurantes")
        sections = assigned(html, "secoes")
        if not isinstance(sections.get("abertos", []), list) or not isinstance(sections.get("fechados", []), list):
            raise ValueError("invalid_city_sections")
        children = []
        for value in sorted(Links(html).urls):
            match = STORE.fullmatch(value)
            if not match:
                continue
            try:
                candidate = store_metadata(value, city)
            except ValueError:
                continue
            matched = [item for item in restaurants.values() if isinstance(item, dict) and item.get("slug") == match[3]]
            if len(matched) != 1 or type(matched[0].get("id")) is not int or matched[0]["id"] <= 0:
                raise ValueError("unresolved_city_store_identity")
            candidate["source_store_id"] = str(matched[0]["id"])
            children.append(("store", value, candidate))
        if not children:
            raise ValueError("empty_or_unrecognized_city")
        return children, []
    match = STORE.fullmatch(url)
    store_metadata(url, metadata["city"], metadata.get("source_store_id"))
    payload = assigned(html, "restaurantenovo")
    if type(payload.get("id")) is not int or payload["id"] <= 0:
        raise ValueError("invalid_store_id")
    if metadata.get("source_store_id") is not None and str(payload["id"]) != metadata["source_store_id"]:
        raise ValueError("store_id_mismatch")
    if payload.get("slug") != match[3] or not isinstance(payload.get("cidade"), dict) or payload["cidade"].get("slug") != match[2]:
        raise ValueError("store_identity_mismatch")
    name = payload.get("nome") or payload.get("name")
    if not isinstance(name, str) or not 1 <= len(name.strip()) <= 280:
        raise ValueError("invalid_store_name")
    # Unknown is preferable to interpreting arbitrary text or night-time closure
    # as permanent business closure. Accept only explicit boolean/open fields.
    raw = payload.get("aberto")
    status = "OPEN" if raw is True or raw == 1 or raw == "1" else "CLOSED" if raw is False or raw == 0 or raw == "0" else "UNKNOWN"
    # The real page carries a numeric "status" whose meaning is unproven: keep it only as raw text.
    raw_code = payload.get("status")
    observation = {"city": metadata["city"], "source_store_id": str(payload["id"]),
                   "display_name": name.strip(), "source_url": url, "source_status": status,
                   "observed_at": observed_at, "html_sha256": hashlib.sha256(body).hexdigest(),
                   "contacts": extract_contacts(payload)}
    if type(raw_code) is int or isinstance(raw_code, str) and re.fullmatch(r"[0-9]{1,3}", raw_code):
        observation["raw_status"] = "status=" + str(raw_code)
    return [], [observation]


def retry_delay(headers, now):
    value = next((line.split(":", 1)[1].strip() for line in headers.splitlines() if line.lower().startswith("retry-after:")), "")
    try:
        seconds = int(value) if value.isdigit() else email.utils.parsedate_to_datetime(value).timestamp() - now
        return max(120, seconds)
    except (ValueError, TypeError, OverflowError):
        return 120


def classify(response, now):
    code = response["code"]
    if code in (404, 410):
        return "unavailable", "http_unavailable", 0
    if code in (401, 403):
        return "blocked", "access_denied", 0
    if code == 429:
        return "retry", "rate_limited", retry_delay(response.get("headers", ""), now)
    if code in (0, 408) or 500 <= code < 600:
        return "retry", "transient_failure", 20
    if response.get("transport_error") or code != 200:
        return "review", "redirect_or_http_rejected", 0
    if not response.get("content_type", "").lower().startswith("text/html"):
        return "review", "not_html", 0
    return "succeeded", None, 0


class CurlTransport:
    """Public source only: no login, cookies, proxy, redirects, assets or retries."""
    def __init__(self, enabled=False):
        self.enabled = enabled

    def fetch(self, url, timeout):
        if not self.enabled:
            raise ValueError("public_source_disabled")
        if url != DIRECTORY and not CITY.fullmatch(url) and not STORE.fullmatch(url):
            raise ValueError("source_url_not_allowed")
        with tempfile.TemporaryDirectory(prefix="aiqfome-nightly-request-") as temporary:
            root = Path(temporary)
            try:
                result = subprocess.run([
                    "curl", "-q", "--http1.1", "--silent", "--show-error", "--noproxy", "*",
                    "--proto", "=https", "--max-redirs", "0", "--connect-timeout", str(min(10, timeout)),
                    "--max-time", str(timeout), "--max-filesize", str(MAX_BYTES),
                    "-A", "EVA-Public-Catalog-Research/Nightly-1", "-H", "Accept: text/html",
                    "-D", str(root / "headers"), "-o", str(root / "body"),
                    "-w", "%{http_code}\n%{content_type}\n%{url_effective}", url],
                    capture_output=True, timeout=timeout)
            except subprocess.TimeoutExpired:
                return {"code": 0, "body": b"", "transport_error": True}
            lines = result.stdout.decode(errors="replace").splitlines() + ["", "", ""]
            with (root / "body").open("rb") if (root / "body").exists() else contextlib.nullcontext(None) as stream:
                body = stream.read(MAX_BYTES + 1) if stream else b""
            return {"code": int(lines[0]) if lines[0].isdigit() else 0,
                    "content_type": lines[1], "body": body,
                    "transport_error": result.returncode != 0 or lines[2] != url or len(body) > MAX_BYTES,
                    "headers": (root / "headers").read_text(errors="replace") if (root / "headers").exists() else ""}


class BridgeSender:
    """Narrow, opt-in metadata delivery. The source never receives this secret."""
    def __init__(self, endpoint, secret, enabled=False):
        try:
            parsed = urllib.parse.urlsplit(endpoint)
            port = parsed.port
        except ValueError as error:
            raise ValueError("bridge_disabled_or_invalid_endpoint") from error
        try:
            secret_bytes = len(secret.encode("utf-8"))
        except UnicodeError as error:
            raise ValueError("bridge_disabled_or_invalid_endpoint") from error
        local = parsed.hostname in ("127.0.0.1", "localhost", "::1")
        eva_endpoint = parsed.scheme == "https" and parsed.hostname == EVA_SUPABASE_HOST and port in (None, 443)
        if (not enabled or not 32 <= secret_bytes <= 4096 or secret != secret.strip()
                or re.search(r"[\x00-\x1f\x7f]", secret)
                or re.search(r"[\x00-\x20\x7f]", endpoint)
                or "?" in endpoint or "#" in endpoint
                or parsed.username or parsed.password or parsed.query or parsed.fragment
                or parsed.path != CATALOG_INGEST_PATH
                or not (eva_endpoint or parsed.scheme == "http" and local)):
            raise ValueError("bridge_disabled_or_invalid_endpoint")
        self.endpoint, self.secret = endpoint, secret

    def __call__(self, payload, timeout=15):
        body = canonical(payload).encode()
        if len(body) > 65536:
            raise ValueError("bridge_payload_too_large")
        # Socket timeouts alone do not bound a slow-drip HTTP response. curl plus
        # subprocess timeout enforces total time. Secret goes through stdin only.
        escaped = self.secret.replace("\\", "\\\\").replace('"', '\\"')
        config = ('header = "x-eva-internal-secret: ' + escaped + '"\n').encode()
        timeout = min(15, timeout)
        with tempfile.TemporaryDirectory(prefix="aiqfome-nightly-bridge-") as temporary:
            root = Path(temporary)
            with (root / "payload").open("xb") as stream:
                stream.write(body)
            os.chmod(root / "payload", 0o600)
            try:
                result = subprocess.run([
                    "curl", "-q", "--config", "-", "--silent", "--show-error", "--noproxy", "*",
                    "--proto", "=http,https", "--max-redirs", "0", "--max-time", str(timeout),
                    "--max-filesize", "65536", "--header", "Content-Type: application/json",
                    "--data-binary", "@" + str(root / "payload"), "-o", str(root / "response"),
                    "-w", "%{http_code}", self.endpoint], input=config, capture_output=True, timeout=timeout)
            except subprocess.TimeoutExpired as error:
                raise TimeoutError("bridge_deadline_exceeded") from error
            if result.returncode or result.stdout != b"200" or not (root / "response").exists():
                raise ValueError("bridge_response_rejected")
            with (root / "response").open("rb") as stream:
                raw = stream.read(65537)
            if len(raw) > 65536:
                raise ValueError("bridge_response_rejected")
        return json.loads(raw)


SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS cycles(day TEXT PRIMARY KEY,requests INTEGER NOT NULL DEFAULT 0,status TEXT NOT NULL DEFAULT 'PLANNED');
CREATE TABLE IF NOT EXISTS resources(url TEXT PRIMARY KEY,kind TEXT NOT NULL,metadata TEXT NOT NULL,first_seen REAL NOT NULL,last_success REAL,hold TEXT);
CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY,url TEXT NOT NULL,cycle TEXT NOT NULL,priority INTEGER NOT NULL,reason TEXT NOT NULL,status TEXT NOT NULL DEFAULT 'pending',attempts INTEGER NOT NULL DEFAULT 0,not_before REAL NOT NULL DEFAULT 0,token TEXT,lease_until REAL,created_at REAL NOT NULL,last_error TEXT,UNIQUE(url,cycle));
CREATE UNIQUE INDEX IF NOT EXISTS active_resource ON jobs(url) WHERE status IN ('pending','running');
CREATE TABLE IF NOT EXISTS receipts(id TEXT PRIMARY KEY,job_id TEXT NOT NULL,attempt INTEGER NOT NULL,payload TEXT NOT NULL,UNIQUE(job_id,attempt));
CREATE TABLE IF NOT EXISTS outbox(id TEXT PRIMARY KEY,payload TEXT NOT NULL,status TEXT NOT NULL DEFAULT 'pending',attempts INTEGER NOT NULL DEFAULT 0,next_attempt REAL NOT NULL DEFAULT 0,last_error TEXT);
"""


class Worker:
    def __init__(self, state, transport=None, clock=None, canary=False, promote_canary=False,
                 cities=(), max_stores=None):
        self.state = Path(state)
        self.clock = clock or Clock()
        self.transport = transport or CurlTransport()
        self.canary = bool(canary)
        # Explicit city allow-list (e.g. "maringa-PR"): the operator picks the cities, the
        # canary caps become "those cities" and "N stores each" instead of "any 2 cities".
        self.cities = tuple(dict.fromkeys(city_url(value) for value in cities))
        if len(self.cities) > HARD_MAX_CITIES:
            raise ValueError("too_many_cities")
        if max_stores is not None and not self.cities:
            raise ValueError("max_stores_requires_cities")
        if max_stores is not None and not 1 <= max_stores <= HARD_MAX_STORES_PER_CITY:
            raise ValueError("invalid_max_stores")
        self.max_cities = len(self.cities) or CANARY_MAX_CITIES
        self.max_stores = max_stores or CANARY_MAX_STORES_PER_CITY
        if (self.state / "jobs.sqlite3").exists() or (self.state / "identity.json").exists():
            raise ValueError("historical_collector_state_not_allowed")
        self.state.mkdir(parents=True, exist_ok=True)
        (self.state / "snapshots").mkdir(exist_ok=True)
        self.db = sqlite3.connect(self.state / "nightly.sqlite3", timeout=5, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.executescript(SCHEMA)
        with self.transaction():
            self.db.execute("INSERT OR IGNORE INTO meta VALUES('version',?)", (VERSION,))
            if self.get("version") != VERSION:
                raise ValueError("state_version_mismatch")
            expected_scope = "canary" if self.canary else "full"
            current_scope = self.get("source_scope", "")
            if not current_scope:
                tables = ("resources", "jobs", "receipts", "outbox", "cycles")
                has_database_state = any(
                    self.db.execute("SELECT count(*) FROM " + table).fetchone()[0] for table in tables
                )
                snapshots = self.state / "snapshots"
                has_snapshots = snapshots.is_dir() and any(snapshots.iterdir())
                if self.canary and (has_database_state or has_snapshots):
                    raise ValueError("canary_requires_fresh_state")
                self.put("source_scope", expected_scope)
            elif current_scope != expected_scope:
                if current_scope == "canary" and expected_scope == "full" and promote_canary:
                    self.put("source_scope", "full")
                else:
                    raise ValueError("source_scope_promotion_required")
            if self.canary:
                self._assert_canary_state_within_limits()

    def close(self):
        self.db.close()

    @contextlib.contextmanager
    def transaction(self):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            yield
            self.db.execute("COMMIT")
        except BaseException:
            self.db.execute("ROLLBACK")
            raise

    @contextlib.contextmanager
    def lock(self):
        with (self.state / "nightly.lock").open("a") as stream:
            if fcntl is not None:
                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                yield
            finally:
                if fcntl is not None:
                    fcntl.flock(stream, fcntl.LOCK_UN)

    def get(self, key, default="0"):
        row = self.db.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
        return row[0] if row else default

    def put(self, key, value):
        self.db.execute("INSERT INTO meta VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", (key, str(value)))

    def _canary_resource_counts(self):
        city_keys = set()
        for row in self.db.execute("SELECT metadata FROM resources WHERE kind='city'"):
            metadata = json.loads(row[0])
            key = metadata.get("source_key") if isinstance(metadata, dict) else None
            if not isinstance(key, str) or not key:
                raise ValueError("canary_city_metadata_invalid")
            city_keys.add(key)
        stores_by_city = {}
        for row in self.db.execute("SELECT metadata FROM resources WHERE kind='store'"):
            metadata = json.loads(row[0])
            city = metadata.get("city") if isinstance(metadata, dict) else None
            key = city.get("source_key") if isinstance(city, dict) else None
            if key not in city_keys:
                raise ValueError("canary_store_city_mismatch")
            stores_by_city[key] = stores_by_city.get(key, 0) + 1
        return city_keys, stores_by_city

    def _assert_canary_state_within_limits(self):
        city_keys, stores_by_city = self._canary_resource_counts()
        if len(city_keys) > self.max_cities:
            raise ValueError("canary_city_limit_exceeded")
        if any(count > self.max_stores for count in stores_by_city.values()):
            raise ValueError("canary_store_limit_exceeded")

    def enqueue(self, kind, url, metadata, cycle):
        prior = self.db.execute("SELECT * FROM resources WHERE url=?", (url,)).fetchone()
        if prior and prior["hold"]:
            return
        if self.canary and prior is None and kind == "city":
            city_keys, _ = self._canary_resource_counts()
            if len(city_keys) >= self.max_cities:
                return
        if self.canary and prior is None and kind == "store":
            city = metadata.get("city") if isinstance(metadata, dict) else None
            city_key = city.get("source_key") if isinstance(city, dict) else None
            if not isinstance(city_key, str) or not city_key:
                raise ValueError("canary_store_city_metadata_invalid")
            city_keys, stores_by_city = self._canary_resource_counts()
            if city_key not in city_keys:
                raise ValueError("canary_store_city_mismatch")
            if stores_by_city.get(city_key, 0) >= self.max_stores:
                return
        if prior and kind == "store":
            before = json.loads(prior["metadata"])
            if before.get("source_store_id") and before["source_store_id"] != metadata.get("source_store_id"):
                self.db.execute("UPDATE resources SET hold='identity_conflict' WHERE url=?", (url,))
                self.db.execute("UPDATE jobs SET status='review',last_error='identity_conflict' WHERE url=? AND status='pending'", (url,))
                return
        self.db.execute("INSERT INTO resources(url,kind,metadata,first_seen) VALUES(?,?,?,?) ON CONFLICT(url) DO UPDATE SET metadata=excluded.metadata", (url, kind, canonical(metadata), self.clock.now()))
        priority = 0 if kind == "directory" else (10 if prior is None else 15) if kind == "city" else 20 if prior is None or prior["last_success"] is None else 30
        reason = "discovery" if kind != "store" else "new_store" if priority == 20 else "refresh"
        self.db.execute("INSERT OR IGNORE INTO jobs(id,url,cycle,priority,reason,created_at) VALUES(?,?,?,?,?,?)", (str(uuid.uuid4()), url, cycle, priority, reason, self.clock.now()))

    def plan(self):
        day, _, _ = window(self.clock.now())
        with self.transaction():
            self.db.execute("INSERT OR IGNORE INTO cycles(day) VALUES(?)", (day,))
            if self.cities:  # chosen cities are fetched directly; no directory crawl needed
                for url in self.cities:
                    self.enqueue("city", url, city_metadata(url), day)
            else:
                self.enqueue("directory", DIRECTORY, {}, day)
            for resource in self.db.execute("SELECT * FROM resources WHERE kind='city' AND hold IS NULL ORDER BY coalesce(last_success,0),first_seen").fetchall():
                self.enqueue("city", resource["url"], json.loads(resource["metadata"]), day)
            for resource in self.db.execute("SELECT * FROM resources WHERE kind='store' AND hold IS NULL ORDER BY coalesce(last_success,0),first_seen").fetchall():
                self.enqueue("store", resource["url"], json.loads(resource["metadata"]), day)
        return day

    def seed(self, path):
        """Read an immutable capture export without opening its mutable state."""
        if self.canary:
            raise ValueError("canary_seed_not_allowed")
        with self.transaction(), Path(path).open() as source:
            for line in source:
                item = json.loads(line)
                match = STORE.fullmatch(item.get("source_url", ""))
                if not match:
                    raise ValueError("invalid_seed_url")
                city = city_metadata("https://aiqfome.com/restaurantes/" + match[2] + "-" + match[1])
                expected_key = match[2] + "-" + match[1]
                if item.get("city_key") != expected_key:
                    raise ValueError("seed_city_mismatch")
                metadata = store_metadata(item["source_url"], city, item.get("source_store_id"))
                for kind, url, data in (("city", city["source_url"], city), ("store", item["source_url"], metadata)):
                    self.db.execute("INSERT OR IGNORE INTO resources(url,kind,metadata,first_seen,last_success) VALUES(?,?,?,?,?)", (url, kind, canonical(data), self.clock.now(), 0 if kind == "store" else None))

    def claim(self, day, deadline, monotonic_deadline):
        now = self.clock.now()
        if now + TIMEOUT + MARGIN >= deadline or self.clock.monotonic() + TIMEOUT + MARGIN >= monotonic_deadline:
            return None
        with self.transaction():
            if self.get("circuit") != "0" or now < max(float(self.get("next_request")), float(self.get("cooldown"))):
                return None
            if self.db.execute("SELECT requests FROM cycles WHERE day=?", (day,)).fetchone()[0] >= BUDGET:
                return None
            self.db.execute("UPDATE jobs SET status=CASE WHEN attempts>=? THEN 'review' ELSE 'pending' END,token=NULL,last_error='lease_expired' WHERE status='running' AND lease_until<=?", (MAX_ATTEMPTS, now))
            # Every fifth successful reservation favors city discovery. Otherwise
            # newly discovered stores precede known-city scans and old refreshes.
            count = self.db.execute("SELECT requests FROM cycles WHERE day=?", (day,)).fetchone()[0]
            job = self.db.execute("SELECT j.*,r.kind,r.metadata FROM jobs j JOIN resources r ON r.url=j.url WHERE j.status='pending' AND j.not_before<=? AND r.hold IS NULL ORDER BY CASE WHEN j.priority=0 THEN 0 WHEN j.priority=10 THEN 1 WHEN j.priority=15 AND ? % 5=0 THEN 2 WHEN j.priority=20 THEN 3 WHEN j.priority=15 THEN 4 ELSE 5 END,coalesce(r.last_success,0),j.created_at,j.id LIMIT 1", (now, count)).fetchone()
            if not job:
                return None
            token = str(uuid.uuid4())
            self.db.execute("UPDATE jobs SET status='running',attempts=attempts+1,token=?,lease_until=? WHERE id=?", (token, now + TIMEOUT + MARGIN, job["id"]))
            self.db.execute("UPDATE cycles SET requests=requests+1,status='RUNNING' WHERE day=?", (day,))
            self.put("next_request", now + INTERVAL)
            return {**dict(job), "token": token, "attempts": job["attempts"] + 1}

    def complete(self, job, day, response, observed_at):
        now = self.clock.now()
        status, reason, delay = classify(response, now)
        children, observations, snapshot = [], [], None
        if status == "succeeded":
            try:
                children, observations = parse_page(job["kind"], job["url"], json.loads(job["metadata"]), response["body"], observed_at)
                if self.canary:
                    if job["kind"] == "directory":
                        children = [child for child in children if CITY.fullmatch(child[1])][:self.max_cities]
                    elif job["kind"] == "city":
                        children = sorted(children, key=lambda child: child[1])[:self.max_stores]
            except (ValueError, KeyError, UnicodeError, TypeError) as error:
                status, reason = "review", str(error)[:120]
        receipt_id = str(uuid.uuid5(uuid.NAMESPACE_URL, VERSION + ":" + job["id"] + ":" + str(job["attempts"])))
        if status == "succeeded":
            snapshot = "snapshots/" + receipt_id + ".html.gz"
            target = self.state / snapshot
            packed = gzip.compress(response["body"], mtime=0)
            if target.exists():
                if target.read_bytes() != packed:
                    raise ValueError("immutable_snapshot_conflict")
            else:
                with target.open("xb") as stream:
                    stream.write(packed)
                    stream.flush()
                    os.fsync(stream.fileno())
        receipt = {"receipt_id": receipt_id, "cycle_date": day, "job_id": job["id"],
                   "source_url": job["url"], "observed_at": observed_at, "status": status,
                   "reason": reason, "attempt": job["attempts"], "snapshot": snapshot}
        with self.transaction():
            current = self.db.execute("SELECT status,token FROM jobs WHERE id=?", (job["id"],)).fetchone()
            if current[0] == "succeeded" and self.db.execute("SELECT 1 FROM receipts WHERE id=?", (receipt_id,)).fetchone():
                return
            if current[0] != "running" or current[1] != job["token"]:
                raise ValueError("stale_lease_token")
            if status == "retry":
                if reason == "rate_limited":
                    self.put("cooldown", max(float(self.get("cooldown")), now + delay))
                delay = max(delay, 20 * job["attempts"])
                final_status = "pending" if job["attempts"] < MAX_ATTEMPTS else "review"
            else:
                final_status = status
            self.db.execute("UPDATE jobs SET status=?,token=NULL,lease_until=NULL,not_before=?,last_error=? WHERE id=?", (final_status, now + delay, reason, job["id"]))
            self.db.execute("INSERT INTO receipts VALUES(?,?,?,?)", (receipt_id, job["id"], job["attempts"], canonical(receipt)))
            if status in ("blocked", "unavailable", "review") or final_status == "review":
                self.db.execute("UPDATE resources SET hold=? WHERE url=?", (reason or "retry_exhausted", job["url"]))
            if status == "blocked":
                self.put("circuit", "access_denied")
            if status == "retry" and job["attempts"] >= MAX_ATTEMPTS:
                self.put("circuit", "retry_exhausted")
            if status == "succeeded":
                self.db.execute("UPDATE resources SET last_success=? WHERE url=?", (now, job["url"]))
                for kind, url, metadata in children:
                    self.enqueue(kind, url, metadata, day)
                if observations:
                    payload = {"operation": "ingest_observations", "receipt_id": receipt_id,
                               "cycle_date": day, "observations": observations}
                    self.db.execute("INSERT INTO outbox(id,payload) VALUES(?,?)", (receipt_id, canonical(payload)))

    def run(self, sender=None):
        with self.lock():
            day = self.plan()
            _, deadline, active = window(self.clock.now())
            if not active:
                return self.report("OUTSIDE_WINDOW")
            monotonic_deadline = self.clock.monotonic() + deadline - self.clock.now()
            terminal = "TIME_WINDOW_ENDED"
            while self.clock.now() + TIMEOUT + MARGIN < deadline and self.clock.monotonic() + TIMEOUT + MARGIN < monotonic_deadline:
                if (self.state / "STOP").exists():
                    terminal = "STOPPED"
                    break
                if self.get("circuit") != "0":
                    terminal = "CIRCUIT_OPEN"
                    break
                if shutil.disk_usage(self.state).free < 512 * 1024 * 1024 + 2 * MAX_BYTES:
                    terminal = "RESOURCE_PRESSURE"
                    break
                if self.db.execute("SELECT requests FROM cycles WHERE day=?", (day,)).fetchone()[0] >= BUDGET:
                    terminal = "REQUEST_BUDGET_REACHED"
                    break
                if sender:
                    self._deliver(sender, 1, day, deadline, monotonic_deadline)
                job = self.claim(day, deadline, monotonic_deadline)
                if job is None:
                    pending = self.db.execute("SELECT min(j.not_before) FROM jobs j JOIN resources r ON r.url=j.url WHERE j.status='pending' AND r.hold IS NULL").fetchone()[0]
                    running = self.db.execute("SELECT min(lease_until) FROM jobs WHERE status='running'").fetchone()[0]
                    outgoing = self.db.execute("SELECT min(next_attempt) FROM outbox WHERE status='pending'").fetchone()[0] if sender else None
                    if pending is None and running is None and outgoing is None:
                        terminal = "QUEUE_DRAINED"
                        break
                    target = max(float(self.get("next_request")), float(self.get("cooldown")), min(value for value in (pending, running, outgoing) if value is not None))
                    self.clock.sleep(min(1, max(0.01, target - self.clock.now())))
                    continue
                observed_at = stamp(self.clock.now())
                remaining = min(deadline - self.clock.now(), monotonic_deadline - self.clock.monotonic()) - MARGIN
                if remaining <= 0:
                    break
                try:
                    response = self.transport.fetch(job["url"], min(TIMEOUT, remaining))
                except (OSError, subprocess.SubprocessError):
                    response = {"code": 0, "body": b"", "transport_error": True}
                self.complete(job, day, response, observed_at)
            self.db.execute("UPDATE cycles SET status=? WHERE day=?", (terminal, day))
            return self.report(terminal)

    def deliver(self, sender, limit=100):
        """Same daily window, total HTTP budget and spacing as source requests."""
        if not 1 <= limit <= 100:
            raise ValueError("invalid_outbox_budget")
        with self.lock():
            day = self.plan()
            _, deadline, active = window(self.clock.now())
            if not active:
                return 0
            return self._deliver(sender, limit, day, deadline, self.clock.monotonic() + deadline - self.clock.now())

    def _deliver(self, sender, limit, day, deadline, monotonic_deadline):
        acknowledged = 0
        for item in self.db.execute("SELECT * FROM outbox WHERE status='pending' AND next_attempt<=? ORDER BY rowid LIMIT ?", (self.clock.now(), limit)).fetchall():
            while self.clock.now() < float(self.get("next_request")):
                if self.clock.now() + 15 + MARGIN >= deadline or self.clock.monotonic() + 15 + MARGIN >= monotonic_deadline or (self.state / "STOP").exists():
                    return acknowledged
                self.clock.sleep(min(1, float(self.get("next_request")) - self.clock.now()))
            if self.clock.now() + 15 + MARGIN >= deadline or self.clock.monotonic() + 15 + MARGIN >= monotonic_deadline or (self.state / "STOP").exists():
                return acknowledged
            with self.transaction():
                if self.db.execute("SELECT requests FROM cycles WHERE day=?", (day,)).fetchone()[0] >= BUDGET:
                    return acknowledged
                self.db.execute("UPDATE cycles SET requests=requests+1 WHERE day=?", (day,))
                self.put("next_request", self.clock.now() + INTERVAL)
            payload = json.loads(item["payload"])
            try:
                timeout = min(15, deadline - self.clock.now() - MARGIN, monotonic_deadline - self.clock.monotonic() - MARGIN)
                result = sender(payload, timeout=timeout)
                if not isinstance(result, dict) or result.get("receipt_id") != item["id"] or result.get("accepted") is not True:
                    raise ValueError("bridge_receipt_not_acknowledged")
                self.db.execute("UPDATE outbox SET status='acknowledged',attempts=attempts+1,last_error=NULL WHERE id=?", (item["id"],))
                acknowledged += 1
            except (OSError, ValueError, TimeoutError):
                self.db.execute("UPDATE outbox SET attempts=attempts+1,next_attempt=?,last_error='bridge_delivery_unconfirmed' WHERE id=?", (self.clock.now() + min(3600, 60 * 2 ** min(item["attempts"], 6)), item["id"]))
        return acknowledged

    def report(self, status="STATUS"):
        canary_counts = None
        if self.canary:
            city_keys, stores_by_city = self._canary_resource_counts()
            canary_counts = {"max_cities": self.max_cities,
                             "max_stores_per_city": self.max_stores,
                             "cities": len(city_keys), "stores_by_city": stores_by_city}
            if self.cities:
                canary_counts["city_allowlist"] = list(self.cities)
        return {"version": VERSION, "status": status, "timezone": str(TZ), "window": "00:00-06:00",
                "request_interval_seconds": INTERVAL, "nightly_request_budget": BUDGET,
                "source_scope": self.get("source_scope", "unknown"),
                "canary_resources": canary_counts,
                "jobs": dict(self.db.execute("SELECT status,count(*) FROM jobs GROUP BY status")),
                "outbox": dict(self.db.execute("SELECT status,count(*) FROM outbox GROUP BY status")),
                "cooldown_until": float(self.get("cooldown")), "circuit": self.get("circuit"),
                "bridge_transport": "EXPLICIT_DELIVERY_REQUIRED", "crm_writes_supported": False,
                "source_transport_enabled": bool(getattr(self.transport, "enabled", False))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("init", "status", "run", "deliver"))
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--seed", type=Path)
    parser.add_argument("--enable-public-source", action="store_true")
    parser.add_argument("--enable-bridge", action="store_true")
    parser.add_argument("--city", action="append", default=[], metavar="CHAVE",
                        help="cidade a coletar, ex. maringa-PR (repita para mais de uma; ou AIQFOME_NIGHTLY_CITIES=a-PR,b-SC)")
    parser.add_argument("--max-stores-per-city", type=int, help="teto de lojas por cidade (padrao 20; maximo 2000); exige --city")
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--canary", action="store_true", help="limit discovery to two cities and twenty stores per city")
    scope.add_argument("--full-catalog", action="store_true", help="promote to full catalog; requires a separate exact ACK")
    arguments = parser.parse_args()
    canary = not arguments.full_catalog
    if arguments.seed and canary:
        parser.error("immutable URL seeds require explicit --full-catalog scope")
    source_ack = os.environ.get("AIQFOME_NIGHTLY_SOURCE_ACK") == "PUBLIC_NIGHTLY_COLLECTION_APPROVED"
    bridge_ack = os.environ.get("AIQFOME_NIGHTLY_BRIDGE_ACK") == "ADDITIVE_CATALOG_DELIVERY_APPROVED"
    full_scope_ack = os.environ.get("AIQFOME_NIGHTLY_FULL_SCOPE_ACK") == "FULL_PUBLIC_CATALOG_APPROVED"
    if arguments.mode == "run":
        if not arguments.enable_public_source or not source_ack:
            parser.error("public source disabled; separate activation and exact source ACK required")
        if not arguments.enable_bridge or not bridge_ack:
            parser.error("EVA bridge disabled; source runs require the exact bridge ACK")
        if arguments.full_catalog and not full_scope_ack:
            parser.error("full catalog scope requires its separate exact ACK")
    if arguments.mode == "deliver" and (not arguments.enable_bridge or not bridge_ack):
        parser.error("EVA bridge disabled; delivery requires the exact bridge ACK")
    sender = None
    if arguments.mode in ("run", "deliver"):
        sender = BridgeSender(os.environ.get("AIQFOME_NIGHTLY_BRIDGE_URL", ""),
                              os.environ.get("AIQFOME_CATALOG_SYNC_SECRET", ""),
                              enabled=True)
    cities = arguments.city or [value for value in os.environ.get("AIQFOME_NIGHTLY_CITIES", "").split(",") if value.strip()]
    if canary and exceeds_canary_scope(cities, arguments.max_stores_per_city) and not full_scope_ack:
        parser.error("cidades x lojas acima do canario (2x20) exigem AIQFOME_NIGHTLY_FULL_SCOPE_ACK=FULL_PUBLIC_CATALOG_APPROVED")
    try:
        worker = Worker(arguments.state, CurlTransport(arguments.mode == "run"),
                        canary=canary,
                        promote_canary=arguments.full_catalog and arguments.mode in ("init", "run"),
                        cities=cities, max_stores=arguments.max_stores_per_city)
    except ValueError as error:
        parser.error(str(error))
    try:
        if arguments.mode == "init":
            if arguments.seed:
                worker.seed(arguments.seed)
            worker.plan()
        if arguments.mode == "deliver":
            print(canonical({"acknowledged": worker.deliver(sender), **worker.report()}))
        else:
            print(canonical(worker.run(sender) if arguments.mode == "run" else worker.report()))
    finally:
        worker.close()


if __name__ == "__main__":
    main()
