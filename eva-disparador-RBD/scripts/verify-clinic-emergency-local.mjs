import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";

const container = "eva-clinic-emergency-fixture-20260905";
const database = `emergency_fixture_${process.pid}`;
function run(args, input = "") {
  return new Promise((resolve, reject) => {
    const child = spawn("docker", args, { stdio: ["pipe", "pipe", "pipe"] });
    let out = "",
      err = "";
    child.stdout.on("data", (v) => (out += v));
    child.stderr.on("data", (v) => (err += v));
    child.on("error", reject);
    child.on("close", (code) => (code === 0 ? resolve(out.trim()) : reject(new Error(err))));
    child.stdin.end(input);
  });
}
const [inspection] = JSON.parse(await run(["inspect", container]));
assert.equal(inspection.Name, `/${container}`);
assert.equal(inspection.State.Running, true);
assert.equal(inspection.HostConfig.NetworkMode, "none");
assert.equal(inspection.HostConfig.Privileged, false);
assert.equal(Object.keys(inspection.HostConfig.PortBindings || {}).length, 0);
assert.equal(
  (inspection.Mounts || []).some((m) => m.Type === "bind"),
  false,
);
const sql = (s, db = database) =>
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
      "postgres",
      "-d",
      db,
    ],
    s,
  );
assert.equal(
  await sql(`select count(*) from pg_database where datname='${database}'`, "postgres"),
  "0",
);
await sql(`create database ${database}`, "postgres");
await sql(`
do $$ begin
if not exists(select from pg_roles where rolname='anon') then create role anon; end if;
if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
if not exists(select from pg_roles where rolname='service_role') then create role service_role; end if;
end $$;
create schema auth; create schema private;
create function auth.role() returns text language sql stable as $$select nullif(current_setting('request.jwt.claim.role',true),'')$$;
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create table auth.users(id uuid primary key);
create table public.crm_empresas(id uuid primary key);
create table public.eva_products(id uuid primary key);
-- The production registry uses crm_leads.id as its canonical primary key;
-- tenant scope is independently asserted by the authorization function.
create table public.crm_leads(empresa_id uuid not null,id uuid primary key);
create table public.agents(id uuid primary key,empresa_id uuid);
create table public.eva_clinic_appointment_requests(id uuid primary key,empresa_id uuid,product_id uuid,beneficiary_client_id uuid);
create table public.eva_client_auth_links(empresa_id uuid,client_id uuid,user_id uuid,status text);
create table public.eva_identity_profiles(user_id uuid primary key,cpf_digits text,status text);
create table public.eva_clinic_product_config(id uuid,empresa_id uuid,product_id uuid,provider_key text,enabled boolean,effect_mode text,default_agent_id uuid,base_url text);
create table public.eva_clinic_provider_bindings(empresa_id uuid,product_id uuid,client_id uuid,provider_key text,status text,last_verified_at timestamptz,metadata jsonb,provider_client_ref_hash text);
create table public.eva_clinic_entitlements(id uuid primary key,empresa_id uuid,product_id uuid,client_id uuid,entitlement_type text,status text,remaining_uses integer,valid_from timestamptz,valid_until timestamptz,updated_at timestamptz);
create table public.eva_finance_payments(id uuid primary key,empresa_id uuid,provider text,status text,provider_payment_id text,amount_cents bigint,raw_event_id text);
create table private.eva_finance_asaas_event_inbox(id uuid primary key,empresa_id uuid,account_ref text,event_id text,normalized_event jsonb);
create table public.eva_reason_codes(code text primary key);
insert into public.eva_reason_codes values('CLINIC_OPERATION'),('SYSTEM_RECONCILIATION');
create table public.eva_event_ledger(empresa_id uuid,product_id uuid,aggregate_type text,aggregate_id uuid,event_type text,reason_code text references public.eva_reason_codes(code),payload jsonb,actor_user_id uuid);
create function private.eva_has_capability(uuid,text,uuid) returns boolean language sql as $$
  select $3 in (select user_id from public.eva_client_auth_links where empresa_id=$1 and status='ACTIVE')
$$;
create function private.eva_has_capability(uuid,uuid,text) returns boolean language sql as $$select false$$;
create function private.eva_client_has_entitlement(uuid,uuid,uuid,text) returns boolean language sql as $$select true$$;
create function private.eva_current_client_id(uuid,uuid) returns uuid language sql as $$select client_id from public.eva_client_auth_links where empresa_id=$1 and user_id=$2 and status='ACTIVE'$$;
create function private.eva_client_relationship_active(uuid,uuid,uuid,uuid) returns boolean language sql as $$select $3=$4$$;
create function private.eva_can_operate_beneficiary(uuid,uuid,uuid,uuid) returns boolean language sql as $$select private.eva_current_client_id($1,$4)=$3$$;
`);
await sql(
  await readFile(
    new URL(
      "../supabase/migrations/20260905194753_eva_clinic_emergency_sessions.sql",
      import.meta.url,
    ),
    "utf8",
  ),
);
const id = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const [company, product, patient, actor, agent] = [1, 2, 3, 4, 5].map(id);
await sql(`
insert into auth.users values('${actor}'); insert into crm_empresas values('${company}');
insert into eva_products values('${product}'); insert into crm_leads values('${company}','${patient}');
insert into agents values('${agent}','${company}');
insert into eva_client_auth_links values('${company}','${patient}','${actor}','ACTIVE');
insert into eva_identity_profiles values('${actor}','52998224725','active');
insert into eva_clinic_product_config values('${id(6)}','${company}','${product}','MOBIMEDICAL',true,'ACTIVE','${agent}','https://clinic.invalid');
insert into eva_clinic_provider_bindings values('${company}','${product}','${patient}','MOBIMEDICAL','ACTIVE',now(),'{"identityHashScheme":"sha256-cpf-digits-v1"}',encode(sha256(convert_to('52998224725','UTF8')),'hex'));
`);
const service = "set role service_role; set request.jwt.claim.role='service_role';";
await sql(
  `insert into eva_clinic_appointment_requests values('${id(7)}','${company}','${product}','${patient}')`,
);
const document = `select public.eva_clinic_patient_document('${actor}','${id(7)}')`;
assert.ok((await sql(`${service}${document}`)).includes('"patientCpf"'));
await assert.rejects(sql(`set role authenticated;${document}`), /permission denied/);
await assert.rejects(
  sql(`${service}select public.eva_clinic_patient_document('${id(999)}','${id(7)}')`),
  /Clinical access denied/,
);
const claim = (key = id(20)) =>
  `select public.eva_clinic_emergency_session_claim('${actor}','${company}','${product}','${patient}','${key}');`;
const parse = (s) => JSON.parse(s.split("\n").find((l) => l.startsWith("{")));
const claims = (
  await Promise.all([
    sql(`${service}begin;${claim()}select pg_sleep(0.2);commit;`),
    sql(`${service}begin;${claim(id(21))}select pg_sleep(0.2);commit;`),
  ])
).map(parse);
assert.deepEqual(claims.map((x) => x.outcome).sort(), ["CLAIMED", "IN_PROGRESS"]);
const attempt = claims.find((x) => x.outcome === "CLAIMED").attemptId;
const complete = (status, code = "C1", url = "https://clinic.invalid/paciente/a/synthetic") =>
  `select public.eva_clinic_emergency_session_complete('${attempt}','${status}','${code}','${url}',null);`;
await assert.rejects(
  sql(`${service}${complete("ACTIVE", "C1", "https://foreign.invalid/session")}`),
  /Invalid clinical session/,
);
assert.equal(parse(await sql(`${service}${complete("ACTIVE")}`)).status, "ACTIVE");
assert.equal(parse(await sql(`${service}${claim(id(22))}`)).outcome, "ACTIVE");
assert.equal(parse(await sql(`${service}${complete("ACTIVE")}`)).status, "ACTIVE");
await assert.rejects(sql(`${service}${complete("UNKNOWN")}`), /completion conflict/);
// Simulates a future provider-authenticated reconciler, never a public return parameter.
await sql(
  `update private.eva_clinic_emergency_sessions set status='FINISHED',magic_link=null where id='${attempt}'`,
);
assert.equal(
  parse(await sql(`${service}${claim(id(23))}`)).reason,
  "clinic_payment_received_required",
);
await sql(`
insert into eva_clinic_entitlements values('${id(30)}','${company}','${product}','${patient}','PA','ACTIVE',1,now()-interval '1 day',now()+interval '1 day',now());
insert into eva_finance_payments values('${id(31)}','${company}','asaas','confirmed','pay-fixture',100,'evt-fixture');
insert into private.eva_finance_asaas_event_inbox values('${id(32)}','${company}','account-fixture','evt-fixture','{"paymentId":"pay-fixture","eventType":"PAYMENT_CONFIRMED","paymentStatus":"CONFIRMED","grossAmountCents":100,"category":"CONFIRMED"}');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id) values('${id(30)}','${id(31)}','${id(32)}');
`);
assert.equal(
  parse(await sql(`${service}${claim(id(25))}`)).reason,
  "clinic_payment_received_required",
);
await sql(
  `update private.eva_finance_asaas_event_inbox set normalized_event=normalized_event||'{"eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","category":"RECEIVED"}'::jsonb`,
);
await sql(
  `insert into private.eva_finance_asaas_event_inbox values('${id(33)}','${company}','account-fixture','evt-refund','{"paymentId":"pay-fixture","category":"REVIEW_REQUIRED"}')`,
);
assert.equal(
  parse(await sql(`${service}${claim(id(26))}`)).reason,
  "clinic_payment_received_required",
);
// Roll back only this synthetic reversal fixture to exercise eligible paid access.
await sql(`delete from private.eva_finance_asaas_event_inbox where id='${id(33)}'`);
const paid = parse(await sql(`${service}${claim(id(27))}`));
assert.equal(paid.outcome, "CLAIMED");
assert.equal(
  await sql(`select remaining_uses from eva_clinic_entitlements where id='${id(30)}'`),
  "0",
);
await sql(
  `${service}select public.eva_clinic_emergency_session_complete('${paid.attemptId}','UNKNOWN',null,null,null)`,
);
assert.equal(parse(await sql(`${service}${claim(id(28))}`)).outcome, "UNKNOWN");
await sql(`update eva_identity_profiles set cpf_digits='12345678909'`);
await assert.rejects(sql(`${service}${document}`), /Clinical identity not ready/);
assert.equal(parse(await sql(`${service}${claim(id(29))}`)).reason, "clinic_identity_not_ready");
for (const role of ["anon", "authenticated"]) {
  await assert.rejects(sql(`set role ${role};${claim()}`), /permission denied/);
}
await assert.rejects(
  sql(`set role service_role;set request.jwt.claim.role='';${claim()}`),
  /Service role required/,
);
await sql(`update eva_clinic_product_config set effect_mode='OFF'`);
assert.equal(parse(await sql(`${service}${claim(id(24))}`)).reason, "clinic_provider_not_ready");
assert.equal(await sql(`select count(*) from private.eva_clinic_emergency_sessions`), "2");
assert.equal(await sql(`select count(*) from eva_event_ledger`), "4");
console.log(
  JSON.stringify(
    {
      ok: true,
      database,
      scope: "isolated minimal PA SQL fixture, not full schema or provider certification",
      checks: [
        "two connection trial exclusion",
        "active reuse",
        "completion idempotency",
        "foreign URL denied",
        "terminal state preserved",
        "trial not reset",
        "service permissions",
        "effect gate",
      ],
    },
    null,
    2,
  ),
);
