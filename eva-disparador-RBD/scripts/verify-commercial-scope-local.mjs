import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

// Read-only source fixture plus transaction-rolled-back synthetic test writes.
// The named target must be the isolated, no-network container documented in the receipt.
const docker = process.env.COMMERCIAL_SCOPE_DOCKER || "docker";
const container = "eva-commercial-scope-20260905";
const database = "commercial_scope_ready";
const run = (args, input) => {
  const result = spawnSync(docker, args, { input, encoding: "utf8", maxBuffer: 8 * 1024 * 1024 });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr);
  return result.stdout;
};
const [state] = JSON.parse(run(["inspect", container]));
assert.equal(state.Name, `/${container}`);
assert.equal(state.State.Running, true);
assert.equal(state.HostConfig.NetworkMode, "none");
assert.equal(state.HostConfig.Privileged, false);
assert.equal(Object.keys(state.HostConfig.PortBindings || {}).length, 0);
assert.equal(
  state.Mounts.some((mount) => mount.Type === "bind"),
  false,
);
const sql = (input) =>
  run(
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
      "supabase_admin",
      "-d",
      database,
    ],
    input,
  );
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");
const extract = (path, name, schema = "public") => {
  const source = read(path);
  const start = source.indexOf(`create or replace function ${schema}.${name}(`);
  assert.ok(start >= 0);
  const end = source.indexOf("\n$$;", start);
  assert.ok(end > start);
  return source.slice(start, end + 4);
};
const tests = read("supabase/tests/database/eva_commercial_authority_scope.test.sql");
assert.match(tests, /^begin;/);
assert.match(tests.trim(), /rollback;$/);
const baseline = sql(`begin;
drop trigger eva_commercial_authority_record_scope on public.eva_operational_records;
drop trigger eva_commercial_lead_write_scope on public.crm_leads;
${extract("supabase/migrations/20260828113000_eva_commercial_authority_contract.sql", "eva_crm_set_commercial_authority")}
${extract("supabase/migrations/20260820080000_eva_finance_governed_semantics.sql", "eva_command_submit")}
${extract("supabase/migrations/20260820080000_eva_finance_governed_semantics.sql", "eva_apply_record_command", "private")}
${tests.replace(/^begin;/, "")}`);
assert.match(baseline, /^ok 3 - assigned seller/m);
assert.match(baseline, /^not ok 6 - other seller/m);
assert.match(baseline, /^not ok 20 - direct command/m);
assert.match(baseline, /^not ok 22 - another CRM command/m);
assert.match(baseline, /^not ok 27 - portfolio transfer/m);
assert.match(baseline, /^not ok 31 - commercial authority/m);
assert.match(baseline, /^not ok 33 - legacy CRM admin/m);
const candidate = sql(tests);
assert.doesNotMatch(candidate, /^not ok /m);
const planned = Number(candidate.match(/^1\.\.(\d+)$/m)?.[1]);
assert.ok(planned > 0);
assert.equal((candidate.match(/^ok \d+ -/gm) || []).length, planned);
assert.doesNotMatch(candidate, /Looks like you/);
console.log(
  JSON.stringify({
    baselineFailures: (baseline.match(/^not ok /gm) || []).length,
    candidatePassed: planned,
    rollback: true,
    externalEffects: false,
  }),
);
