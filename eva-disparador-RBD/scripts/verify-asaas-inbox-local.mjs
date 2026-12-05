import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { receiveAsaasPaymentEvent } from "../supabase/functions/_shared/asaas-event-inbox.ts";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-asaas-inbox-20260904";
const database = `asaas_inbox_fixture_${process.pid}`;
const docker = process.env.ASAAS_FIXTURE_DOCKER || "docker";
const migrationName = "20260905005132_eva_finance_asaas_event_inbox.sql";
function run(args, input = "") {
  return new Promise((resolve, reject) => {
    const child = spawn(docker, args, { stdio: ["pipe", "pipe", "pipe"] });
    let out = "";
    let err = "";
    child.stdout.on("data", (part) => (out += part));
    child.stderr.on("data", (part) => (err += part));
    child.on("error", reject);
    child.on("close", (code) =>
      code === 0 ? resolve(out.trim()) : reject(new Error(`docker exit ${code}: ${err}`)),
    );
    child.stdin.end(input);
  });
}
const sql = (text, db = database) =>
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
      "-v",
      "VERBOSITY=verbose",
      "-U",
      "postgres",
      "-d",
      db,
    ],
    text,
  );
const [inspection] = JSON.parse(await run(["inspect", container]));
assert.equal(inspection.Name, `/${container}`);
assert.equal(inspection.State.Running, true);
assert.equal(inspection.HostConfig.NetworkMode, "none");
assert.equal(inspection.HostConfig.Privileged, false);
assert.equal(Object.keys(inspection.HostConfig.PortBindings || {}).length, 0);
assert.ok(
  Object.values(inspection.NetworkSettings.Ports || {}).every((bindings) => !bindings?.length),
);
assert.ok(!(inspection.Mounts || []).some((mount) => mount.Type === "bind"));
const migration = await readFile(path.join(root, "supabase/migrations", migrationName), "utf8");
assert.ok(migration.trim());
await sql(`create database ${database};`, "postgres");
await sql(`
do $$ begin
 if not exists(select from pg_roles where rolname='anon') then create role anon; end if;
 if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
 if not exists(select from pg_roles where rolname='service_role') then create role service_role; end if;
end $$;
create schema auth; create schema private;
create function auth.role() returns text language sql stable as
$$ select nullif(current_setting('request.jwt.claim.role',true),'') $$;
create table public.crm_empresas(id uuid primary key);
insert into public.crm_empresas values
('00000000-0000-4000-8000-000000000001'),('00000000-0000-4000-8000-000000000002');
`);
await sql(migration);
const company = "00000000-0000-4000-8000-000000000001";
const otherCompany = "00000000-0000-4000-8000-000000000002";
const event = {
  eventId: "evt_fixture",
  eventType: "PAYMENT_RECEIVED",
  paymentId: "pay_fixture",
  paymentStatus: "RECEIVED",
  grossAmountCents: 14990,
  netAmountCents: null,
  externalReference: null,
  paymentDate: "2026-09-04",
  category: "RECEIVED",
};
const quote = (value) => `'${value.replaceAll("'", "''")}'`;
const receive = (payload = event, tenant = company, account = "fixture_account") =>
  `select public.eva_finance_asaas_event_receive('${tenant}',${quote(account)},${quote(JSON.stringify(payload))}::jsonb);`;
const service = "set role service_role; set request.jwt.claim.role='service_role';";
const parse = (output) => JSON.parse(output.split("\n").find((line) => line.startsWith("{")));
const call = async (statement) => parse(await sql(`${service} ${statement}`));
const denied = (statement, code = "22023", prefix = service) =>
  assert.rejects(sql(`${prefix} ${statement}`), new RegExp(code));
const concurrent = (
  await Promise.all([
    sql(`${service} begin; ${receive()} select pg_sleep(0.5); commit;`),
    sql(`${service} begin; ${receive()} select pg_sleep(0.5); commit;`),
  ])
).map(parse);
assert.equal(concurrent[0].id, concurrent[1].id);
assert.deepEqual(concurrent.map((result) => result.duplicate).sort(), [false, true]);
assert.equal(await sql("select count(*) from private.eva_finance_asaas_event_inbox;"), "1");
const retry = await call(receive());
assert.equal(retry.id, concurrent[0].id);
assert.equal(retry.status, "PENDING_PROCESSING");
assert.equal(retry.duplicate, true);
assert.equal(retry.externalEffects, false);
await denied(receive({ ...event, grossAmountCents: 14991 }), "23505");
await denied(receive(event, otherCompany), "23505");
assert.notEqual((await call(receive(event, otherCompany, "other_account"))).id, retry.id);
await denied(receive({ ...event, cpf: "fixture-private-data" }));
for (const key of [
  "eventId",
  "eventType",
  "paymentId",
  "paymentStatus",
  "category",
  "grossAmountCents",
]) {
  await denied(receive({ ...event, [key]: null }));
  const missing = { ...event };
  delete missing[key];
  await denied(receive(missing));
}
for (const amount of [-1, 0.5, "14990", 9007199254740992]) {
  await denied(receive({ ...event, grossAmountCents: amount }));
}
await denied(receive({ ...event, category: "CONFIRMED" }));
await denied(receive({ ...event, eventType: "CUSTOMER_CREATED" }));
await denied(receive({ ...event, paymentStatus: "CONFIRMED" }));
await denied(
  `select public.eva_finance_asaas_event_receive('${company}',null,${quote(JSON.stringify(event))}::jsonb);`,
);
for (const role of ["service_role", "anon", "authenticated"]) {
  const prefix = `set role ${role}; set request.jwt.claim.role='${role}';`;
  for (const statement of [
    "select * from private.eva_finance_asaas_event_inbox;",
    "insert into private.eva_finance_asaas_event_inbox default values;",
    "update private.eva_finance_asaas_event_inbox set status='PENDING_PROCESSING';",
  ])
    await denied(statement, "42501", prefix);
  if (role !== "service_role") await denied(receive(), "42501", prefix);
}
await denied(receive(), "42501", "set role service_role; set request.jwt.claim.role='';");
assert.equal(await sql("select count(*) from private.eva_finance_asaas_event_inbox;"), "2");
// Full local chain: actual provider normalizer -> inbox helper -> real RPC -> PostgreSQL.
const sqlService = {
  async rpc(name, parameters) {
    assert.equal(name, "eva_finance_asaas_event_receive");
    assert.equal(parameters.p_empresa_id, company);
    assert.equal(parameters.p_account_ref, "chain_fixture");
    const data = await call(
      `select public.eva_finance_asaas_event_receive(${quote(parameters.p_empresa_id)},${quote(parameters.p_account_ref)},${quote(JSON.stringify(parameters.p_event))}::jsonb);`,
    );
    return { data, error: null };
  },
};
const providerPayload = {
  id: "evt_chain_fixture",
  event: "PAYMENT_RECEIVED",
  payment: {
    id: "pay_chain_fixture",
    status: "RECEIVED",
    value: "149.90",
    netValue: "148.75",
    paymentDate: "2026-09-04",
    externalReference: "fixture'quoted-reference",
    customer: "must_not_be_persisted",
    cpfCnpj: "must_not_be_persisted",
  },
};
const chainContext = { empresaId: company, accountRef: "chain_fixture" };
const firstChain = await receiveAsaasPaymentEvent(sqlService, chainContext, providerPayload);
const repeatChain = await receiveAsaasPaymentEvent(sqlService, chainContext, providerPayload);
assert.equal(firstChain.status, "PENDING_PROCESSING");
assert.equal(firstChain.externalEffects, false);
assert.equal(firstChain.duplicate, false);
assert.equal(repeatChain.id, firstChain.id);
assert.equal(repeatChain.duplicate, true);
const stored = JSON.parse(
  await sql(
    "select normalized_event from private.eva_finance_asaas_event_inbox where account_ref='chain_fixture';",
  ),
);
assert.equal(stored.grossAmountCents, 14990);
assert.equal(stored.netAmountCents, 14875);
assert.equal(stored.externalReference, "fixture'quoted-reference");
assert.equal(JSON.stringify(stored).includes("must_not_be_persisted"), false);
assert.equal(await sql("select count(*) from private.eva_finance_asaas_event_inbox;"), "3");
assert.equal(
  await sql(
    "select count(*) from pg_tables where schemaname in ('public','private') and tablename in ('eva_finance_payments','eva_finance_receivables','eva_clinic_entitlements');",
  ),
  "0",
);
console.log(
  JSON.stringify(
    {
      ok: true,
      container,
      database,
      migration: migrationName,
      fixtureScope:
        "minimal PostgreSQL inbox fixture; no financial ledger tables or provider calls",
      checks: [
        "concurrent idempotency",
        "pending retry",
        "payload and tenant conflicts",
        "account isolation",
        "allowlist and null/type/amount checks",
        "no direct table access",
        "RPC role and missing JWT denial",
        "no ledger writes",
        "real normalizer-helper-RPC-PostgreSQL chain with deduplication and PII minimization",
      ],
    },
    null,
    2,
  ),
);
