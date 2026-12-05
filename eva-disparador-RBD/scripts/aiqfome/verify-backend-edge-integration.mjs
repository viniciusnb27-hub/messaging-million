#!/usr/bin/env node
// Offline integration only: Python queue -> real Edge handler -> isolated SQL.
// Never accepts a URL, credential, host port or remote database connection.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import {
  createAiqfomeBaseEnrichmentHandler,
  createAiqfomeCatalogHandler,
} from "../../supabase/functions/_shared/aiqfome-handlers.ts";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const container = process.env.AIQFOME_TEST_CONTAINER;
if (!container || !/^[a-z0-9][a-z0-9_.-]{0,120}$/.test(container))
  throw new Error("Explicit isolated test container required");
const [inspected] = JSON.parse(
  execFileSync("docker", ["inspect", container], { encoding: "utf8" }),
);
assert.equal(inspected.Config.Labels?.["aiqfome.offline-test"], "true");
assert.equal(inspected.HostConfig.NetworkMode, "none");
assert.equal(Object.keys(inspected.HostConfig.PortBindings ?? {}).length, 0);

function sql(statement) {
  return execFileSync(
    "docker",
    [
      "exec",
      "-i",
      container,
      "psql",
      "-X",
      "-qAt",
      "-v",
      "ON_ERROR_STOP=1",
      "-U",
      "postgres",
      "-d",
      "postgres",
    ],
    {
      input: statement,
      encoding: "utf8",
      maxBuffer: 2_000_000,
    },
  ).trim();
}
const payload = JSON.parse(
  execFileSync(
    "python3",
    [
      "-c",
      `
import importlib.util, json, pathlib, tempfile
spec = importlib.util.spec_from_file_location("nightly_fixture", pathlib.Path("scripts/aiqfome/test-nightly-catalog-worker.py"))
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)
clock = fixture.FakeClock()
pages = {}
for url, response in fixture.pages().items():
    pages[url.replace("/loja", "/nightly-offline-e2e")] = {
        **response,
        "body": response["body"].replace(b'123', b'987654321').replace(b'/loja', b'/nightly-offline-e2e').replace(b'"loja"', b'"nightly-offline-e2e"')
    }
with tempfile.TemporaryDirectory(prefix="aiqfome-e2e-offline-") as state:
    worker = fixture.n.Worker(state, fixture.FakeTransport(clock, pages), clock)
    try:
        report = worker.run()
        assert report["outbox"] == {"pending": 1}, report
        print(worker.db.execute("SELECT payload FROM outbox").fetchone()[0])
    finally:
        worker.close()
`,
    ],
    { cwd: root, encoding: "utf8", maxBuffer: 2_000_000 },
  ),
);

// A deliberately synthetic token, not an environment/production credential.
const secret = "offline-synthetic-test-token-".repeat(3);
const environment = {
  AIQFOME_CATALOG_SYNC_ENABLED: "true",
  AIQFOME_CATALOG_SYNC_ACK: "CLINIC_FINALIZED",
  AIQFOME_CATALOG_SYNC_SECRET: secret,
  AIQFOME_BASE_ENRICHMENT_ENABLED: "true",
  AIQFOME_BASE_ENRICHMENT_ACK: "ADDITIVE_BASE_CONFIRMED",
  AIQFOME_BASE_ENRICHMENT_SECRET: secret,
  AIQFOME_BASE_ENRICHMENT_BASE_KEYS: '["nightly-offline-e2e"]',
};
let calls = 0;
const deps = {
  env: (name) => environment[name],
  rpc: async (name, { p_operation, p_payload }) => {
    assert.ok(["eva_aiqfome_catalog_write", "eva_aiqfome_base_enrichment_write"].includes(name));
    assert.match(p_operation, /^[a-z_]+$/);
    calls += 1;
    const hex = Buffer.from(JSON.stringify(p_payload)).toString("hex");
    try {
      const result = sql(`BEGIN;
        SET LOCAL ROLE service_role;
        SET LOCAL request.jwt.claim.role = 'service_role';
        SET LOCAL request.jwt.claims = '{"role":"service_role"}';
        SELECT public.${name}('${p_operation}', convert_from(decode('${hex}', 'hex'),'UTF8')::jsonb);
        COMMIT;`);
      return { data: JSON.parse(result.split("\n").at(-1)), error: null };
    } catch {
      return { data: null, error: { code: "isolated_sql_rejected" } };
    }
  },
};
function request(body, headers = {}) {
  return new Request("http://offline.invalid/functions/v1/aiqfome-catalog-sync", {
    method: "POST",
    headers: { "Content-Type": "application/json", "x-eva-internal-secret": secret, ...headers },
    body: JSON.stringify(body),
  });
}
const catalog = createAiqfomeCatalogHandler(deps);
const beforeDenied = calls;
assert.equal((await catalog(request(payload, { Origin: "https://example.invalid" }))).status, 403);
assert.equal(calls, beforeDenied);

const inserted = await catalog(request(payload));
const first = await inserted.json();
assert.equal(inserted.status, 200, JSON.stringify(first));
assert.equal(first.accepted, true);
assert.equal(first.receipt_id, payload.receipt_id);
const repeated = await catalog(request(payload));
assert.equal(repeated.status, 200, JSON.stringify(await repeated.clone().json()));
assert.equal((await repeated.json()).receipt_id, payload.receipt_id);
const observation = payload.observations[0];
const basePayload = {
  base_key: "nightly-offline-e2e",
  record_ref: "synthetic-established-record",
  base_revision: "revision-1",
  city_source_key: observation.city.source_key,
  source_store_id: observation.source_store_id,
  source_url: observation.source_url,
  provenance: { evidence: "synthetic-offline-fixture" },
  limit: 2,
};
const base = createAiqfomeBaseEnrichmentHandler(deps);
const enriched = await base(request(basePayload));
const result = await enriched.json();
assert.equal(enriched.status, 200, JSON.stringify(result));
assert.equal(result.outcome, "APPEND_ENRICHMENT_VERSION");
assert.equal(result.appended, 1);
const enrichedAgain = await base(request(basePayload));
const repeatResult = await enrichedAgain.json();
assert.equal(enrichedAgain.status, 200, JSON.stringify(repeatResult));
assert.equal(repeatResult.appended, 0);
assert.equal(repeatResult.reference_id, result.reference_id);
const count = sql(
  `SELECT count(*) FROM private.aiqfome_enrichment_versions WHERE base_reference_id='${result.reference_id}'::uuid;`,
);
assert.equal(count, "1");
console.log(
  "AIQFOME_OFFLINE_EDGE_SQL_PIPELINE_PASS python_queue+edge_ingest+SQL+additive_overlay+retry+origin_denial",
);
