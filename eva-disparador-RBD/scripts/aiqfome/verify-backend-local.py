#!/usr/bin/env python3
"""Offline integration proof against a disposable PostgreSQL; never a shared DB.

Run: python3 scripts/aiqfome/verify-backend-local.py
Only locally available Docker images are accepted. No ports or network.
"""

import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
IMAGE = "public.ecr.aws/supabase/postgres:17.6.1.165"
CONTAINER = "aiqfome-offline-" + uuid.uuid4().hex[:12]


def command(args, data=None, check=True):
    result = subprocess.run(args, input=data, text=True, capture_output=True, timeout=90)
    if check and result.returncode:
        raise AssertionError(result.stderr or result.stdout)
    return result


def sql(statement, role=None, check=True):
    if role:
        statement = f"set role {role}; set request.jwt.claim.role='{role}'; set request.jwt.claims='{{\"role\":\"{role}\"}}';\n" + statement
    return command(["docker", "exec", "-i", CONTAINER, "psql", "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-U", "postgres", "-d", "postgres"], statement, check)


def literal(value):
    return "'" + json.dumps(value, ensure_ascii=True).replace("'", "''") + "'::jsonb"


def rpc_statement(name, operation, payload):
    return f"select public.{name}('{operation}',{literal(payload)});"


def rpc(operation, payload, base=False):
    name = "eva_aiqfome_base_enrichment_write" if base else "eva_aiqfome_catalog_write"
    return json.loads(sql(rpc_statement(name, operation, payload), "service_role").stdout.strip())


def denied(statement, role="service_role", match=None):
    result = sql(statement, role, False)
    assert result.returncode != 0, "unexpected success: " + statement
    if match:
        assert match in result.stderr, result.stderr


def observation(store="100", minute=0):
    return {
        "city": {"source_key": "irati-pr", "display_name": "Irati", "source_url": "https://aiqfome.com/restaurantes/irati-PR"},
        "source_store_id": store, "display_name": "Synthetic " + store,
        "source_url": "https://aiqfome.com/PR/irati/store-" + store,
        "source_status": "OPEN", "observed_at": f"2026-09-06T01:{minute:02d}:00Z",
        "html_sha256": "a" * 64, "raw_status": "aberto",
    }


def envelope(items):
    return {"receipt_id": str(uuid.uuid4()), "cycle_date": "2026-09-06", "observations": items}


def reference(store="100", record="original"):
    return {"base_key": "synthetic-base", "record_ref": record, "base_revision": "v1", "city_source_key": "irati-pr",
            "source_store_id": store, "source_url": "https://aiqfome.com/PR/irati/store-" + store, "provenance": {"fixture": True}}


def parallel(statements):
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(statements)) as pool:
        return [result.result() for result in [pool.submit(sql, statement, "service_role") for statement in statements]]


def run():
    command(["docker", "image", "inspect", IMAGE])
    command(["docker", "run", "--detach", "--pull", "never", "--name", CONTAINER,
             "--label", "aiqfome.offline-test=true", "--network", "none", "--memory", "512m",
             "--env", "POSTGRES_PASSWORD=offline-synthetic-only", "--env", "POSTGRES_DB=postgres",
             IMAGE, "postgres", "-c", "listen_addresses=", "-c", "max_connections=20"])
    try:
        for _ in range(60):
            logs = command(["docker", "logs", CONTAINER], check=False)
            initialized = "PostgreSQL init process complete; ready for start up." in logs.stdout
            ready = command(["docker", "exec", CONTAINER, "pg_isready", "-U", "postgres"], check=False)
            if initialized and ready.returncode == 0:
                break
            time.sleep(0.5)
        else:
            raise AssertionError(command(["docker", "logs", CONTAINER]).stdout)
        sql("""
        create schema if not exists private; create schema if not exists auth;
        do $$ begin
          if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
          if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
          if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role bypassrls; end if;
        end $$;
        do $$ begin
          if to_regprocedure('auth.role()') is null then raise exception 'Supabase auth.role fixture unavailable'; end if;
        end $$;
        grant usage on schema auth to anon,authenticated,service_role;
        create extension if not exists pgtap;
        create table public.aiqfome_source_fixture(id text primary key, content jsonb);
        insert into public.aiqfome_source_fixture values('original','{"name":"do not change","revision":1}');
        """)
        original = sql("select row_to_json(t) from public.aiqfome_source_fixture t;").stdout
        for filename in ("20260908161627_aiqfome_commercial_intelligence.sql", "20260908161632_aiqfome_base_enrichment_additive.sql"):
            sql((ROOT / "supabase/migrations" / filename).read_text())
        for filename in ("aiqfome_commercial_intelligence.test.sql", "aiqfome_base_enrichment.test.sql"):
            output = sql((ROOT / "supabase/tests/database" / filename).read_text()).stdout
            assert "not ok" not in output and "Looks like" not in output, output
            assert sum(line.startswith("ok ") for line in output.splitlines()) == 26, output
            print(filename + ": PASS", flush=True)
        payload = envelope([observation(minute=i) for i in range(5)])
        receipt = rpc("ingest_observations", payload)
        assert receipt["appended"] == 5 and receipt["accepted"] is True
        assert rpc("ingest_observations", payload) == receipt
        changed = dict(payload, cycle_date="2026-09-07")
        denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", changed), match="receipt payload conflict")
        assert rpc("ingest_observations", envelope(payload["observations"]))["appended"] == 0
        base = reference()
        first = rpc("upsert_base_reference", dict(base, limit=2), True)
        assert first["appended"] == 2 and first["has_more"]
        second = rpc("upsert_base_reference", dict(base, limit=2, cursor=first["next_cursor"]), True)
        third = rpc("upsert_base_reference", dict(base, limit=2, cursor=second["next_cursor"]), True)
        assert second["appended"] == 2 and third["appended"] == 1 and not third["has_more"]
        assert rpc("upsert_base_reference", base, True)["appended"] == 0
        before = sql("select row_to_json(t) from private.aiqfome_base_references t;").stdout
        rpc("upsert_base_reference", dict(base, base_revision="v2", provenance={"fixture": "new revision"}), True)
        assert sql("select row_to_json(t) from private.aiqfome_base_references t;").stdout == before
        assert sql("select count(*) from private.aiqfome_base_reference_revisions;").stdout.strip() == "2"
        assert rpc("upsert_base_reference", dict(base, provenance={"changed": True}), True)["reason"] == "revision_provenance_conflict"
        assert rpc("upsert_base_reference", reference(record="duplicate"), True)["outcome"] == "REVIEW_REQUIRED"
        assert rpc("upsert_base_reference", reference("999"), True)["outcome"] == "NO_MATCH"
        rpc("ingest_observations", envelope([observation(minute=5)]))
        assert sql("select count(*) from private.aiqfome_enrichment_versions;").stdout.strip() == "6"
        for table in ("aiqfome_base_references", "aiqfome_base_reference_revisions", "aiqfome_enrichment_versions", "aiqfome_catalog_status_observations", "aiqfome_catalog_ingest_receipts"):
            denied(f"delete from private.{table};", "postgres", "immutable")
            denied(f"truncate private.{table} cascade;", "postgres", "immutable")
        denied("update private.aiqfome_base_references set base_revision='tamper';", "postgres", "immutable")
        for invalid in (None, [], {}, dict(base, limit=0), dict(base, limit=101), dict(base, cursor=None), dict(base, provenance=None), dict(base, base_key=" x"), dict(base, source_url="https://aiqfome.com.evil/PR/irati/store-100")):
            denied(rpc_statement("eva_aiqfome_base_enrichment_write", "upsert_base_reference", invalid))
        for invalid in (None, [], {}, dict(payload, observations=[]), dict(payload, observations=[observation()] * 21)):
            denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", invalid))
        for role in ("anon", "authenticated"):
            denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", payload), role, "permission denied")
            denied(rpc_statement("eva_aiqfome_base_enrichment_write", "upsert_base_reference", base), role, "permission denied")
        denied("select * from private.aiqfome_base_references;", match="permission denied")
        denied("select public.eva_aiqfome_catalog_write(null,'{}');")
        denied("select public.eva_aiqfome_base_enrichment_write(null,'{}');")
        denied("set request.jwt.claim.role=''; set request.jwt.claims='{}'; select public.eva_aiqfome_catalog_write('open_run','{}');", match="requires service role")
        conflict = observation(minute=0); conflict["source_status"] = "CLOSED"
        denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", envelope([conflict])), match="identity content conflict")
        mismatch = observation("101"); mismatch["source_url"] = "https://aiqfome.com/SP/other/store-101"
        denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", envelope([mismatch])), match="identity mismatch")
        for bad_time in ("2026-09-06T24:00:00Z", "2026-02-30T00:00:00Z", "yesterday"):
            item = dict(observation("101"), observed_at=bad_time)
            denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", envelope([item])))
        denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", envelope([dict(observation("101"), source_store_id=101)])), match="field types")
        denied(rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", envelope([observation("108"), mismatch])))
        assert sql("select count(*) from private.aiqfome_catalog_stores where source_store_id='108';").stdout.strip() == "0"
        latest = observation("102", 10); latest["display_name"] = "Latest"
        older = observation("102", 2); older["display_name"] = "Old"
        rpc("ingest_observations", envelope([latest])); rpc("ingest_observations", envelope([older]))
        assert sql("select display_name from private.aiqfome_catalog_stores where source_store_id='102';").stdout.strip() == "Latest"
        print("RPC positive/negative, bounded backfill, receipts, immutable revisions, stale events: PASS", flush=True)
        # Same reference, different source race: exactly one confirmed, other review.
        rpc("ingest_observations", envelope([observation("103"), observation("104"), observation("105")]))
        race = [rpc_statement("eva_aiqfome_base_enrichment_write", "upsert_base_reference", reference(store, "racing")) for store in ("103", "104")]
        results = parallel(race)
        outcomes = [json.loads(result.stdout)["outcome"] for result in results]
        assert sorted(outcomes) == ["APPEND_ENRICHMENT_VERSION", "REVIEW_REQUIRED"], outcomes
        race = [rpc_statement("eva_aiqfome_base_enrichment_write", "upsert_base_reference", reference("105", record)) for record in ("source-a", "source-b")]
        outcomes = [json.loads(result.stdout)["outcome"] for result in parallel(race)]
        assert sorted(outcomes) == ["APPEND_ENRICHMENT_VERSION", "REVIEW_REQUIRED"], outcomes
        # Registration holds its store lock before the observation transaction enters.
        rpc("ingest_observations", envelope([observation("106")]))
        registration = "begin;" + rpc_statement("eva_aiqfome_base_enrichment_write", "upsert_base_reference", reference("106", "trigger-race")) + "select pg_sleep(0.4);commit;"
        observation_sql = "select pg_sleep(0.1);" + rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", envelope([observation("106", 1)]))
        parallel([registration, observation_sql])
        assert sql("select count(*) from private.aiqfome_enrichment_versions v join private.aiqfome_base_references r on r.id=v.base_reference_id where r.record_ref='trigger-race';").stdout.strip() == "2"
        # Identical concurrent receipt retries return one cached result.
        p = envelope([observation("107")]); query = rpc_statement("eva_aiqfome_catalog_write", "ingest_observations", p)
        result = parallel([query, query]); assert json.loads(result[0].stdout) == json.loads(result[1].stdout)
        assert sql("select row_to_json(t) from public.aiqfome_source_fixture t;").stdout == original
        plan = sql("set enable_seqscan=off; explain select id,observed_at from private.aiqfome_catalog_status_observations where store_id='00000000-0000-0000-0000-000000000000' and (observed_at,id)>('2026-09-01','00000000-0000-0000-0000-000000000000') order by observed_at,id limit 101;").stdout
        assert "aiqfome_catalog_status_store_observed_idx" in plan, plan
        print("Concurrent reference/source/trigger/receipt and keyset index EXPLAIN: PASS", flush=True)
        edge = ROOT / "scripts/aiqfome/verify-backend-edge-integration.mjs"
        if edge.exists():
            node = shutil.which("node") or "/Users/edersonromualdodacostajunior/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node"
            result = subprocess.run([node, "--experimental-strip-types", str(edge)], env=dict(os.environ, AIQFOME_TEST_CONTAINER=CONTAINER), text=True, timeout=90)
            assert result.returncode == 0, "Edge integration failed"
        print(json.dumps({"status": "PASS", "container": CONTAINER, "network": "none", "ports": [], "production": False}), flush=True)
    finally:
        command(["docker", "rm", "--force", "--volumes", CONTAINER], check=False)


if __name__ == "__main__":
    run()
