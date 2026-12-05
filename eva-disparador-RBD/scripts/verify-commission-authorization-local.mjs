import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile, readdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

// Narrow, no-network PostgreSQL contract for the two public DB7 authorization
// boundaries. It never creates receivables, entitlements, or external effects.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-commission-security-20260905";
const database = `commission_authorization_fixture_${process.pid}`;
const docker = process.env.COMMISSION_AUTHORIZATION_FIXTURE_DOCKER || "docker";

function run(args, input = "") {
  return new Promise((resolve, reject) => {
    const child = spawn(docker, args, { stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (value) => (stdout += value));
    child.stderr.on("data", (value) => (stderr += value));
    child.on("error", reject);
    child.on("close", (code) =>
      code === 0 ? resolve(stdout.trim()) : reject(new Error(`docker exit ${code}: ${stderr}`)),
    );
    child.stdin.end(input);
  });
}

function sql(input, db = database) {
  return run(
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
    input,
  );
}

const [inspection] = JSON.parse(await run(["inspect", container]));
assert.equal(inspection.Name, `/${container}`);
assert.equal(inspection.State.Running, true);
assert.equal(inspection.HostConfig.NetworkMode, "none");
assert.equal(inspection.HostConfig.Privileged, false);
assert.equal(Object.keys(inspection.HostConfig.PortBindings || {}).length, 0);
assert.equal(
  (inspection.Mounts || []).some((mount) => mount.Type === "bind"),
  false,
);

const migrations = await readdir(path.join(root, "supabase/migrations"));
const matches = migrations.filter((name) =>
  name.endsWith("_eva_commission_authorization_preproduction.sql"),
);
assert.equal(matches.length, 1, "Expected exactly one commission authorization migration");
const migration = await readFile(path.join(root, "supabase/migrations", matches[0]), "utf8");
assert.ok(migration.trim(), "Migration must not be empty");
assert.equal(
  await sql(`select count(*) from pg_database where datname='${database}';`, "postgres"),
  "0",
);
await sql(`create database ${database};`, "postgres");

await sql(`
do $$ begin
  if not exists(select from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
create schema auth;
create schema private;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
create table public.crm_empresas(id uuid primary key, active boolean not null default true);
create table public.crm_empresa_members(empresa_id uuid, user_id uuid, active boolean not null default true);
create table private.capability_fixture(empresa_id uuid, user_id uuid, capability text, primary key(empresa_id,user_id,capability));
create function private.eva_is_member(p_empresa_id uuid,p_user_id uuid default auth.uid()) returns boolean language sql stable security definer set search_path=pg_catalog,public,private as $$
  select p_user_id is not null and exists(select 1 from public.crm_empresa_members m join public.crm_empresas e on e.id=m.empresa_id where m.empresa_id=p_empresa_id and m.user_id=p_user_id and m.active and e.active)
$$;
create function private.eva_has_capability(p_empresa_id uuid,p_user_id uuid,p_capability text) returns boolean language sql stable security definer set search_path=pg_catalog,private as $$
  select exists(select 1 from private.capability_fixture where empresa_id=p_empresa_id and user_id=p_user_id and capability=p_capability)
$$;
create function private.eva_v11_runtime_gate_enabled(uuid,text) returns boolean language sql stable as $$ select true $$;
create table private.eva_sales_compensation_plans(
  id uuid primary key, empresa_id uuid, version integer, production_metric text, max_multiplier_bps integer, threshold_cents bigint, tier_step_cents bigint, tier_step_multiplier_bps integer, status text, active_from date, active_until date
);
create table private.eva_sales_seller_profiles(empresa_id uuid,seller_user_id uuid,compensation_plan_id uuid,active boolean);
create function private.eva_sales_period_contracts(uuid,uuid,date) returns table(contract_id uuid,first_payment_id uuid,first_payment_at timestamptz,production_cents bigint,production_sequence integer,cumulative_before_cents bigint,cumulative_after_cents bigint) language sql stable as $$ select null::uuid,null::uuid,null::timestamptz,0::bigint,0,0::bigint,0::bigint where false $$;
create table private.eva_sales_period_closings(
  id uuid primary key, empresa_id uuid, seller_user_id uuid, period_month date, plan_id uuid, plan_version integer, production_metric text, total_production_cents bigint, threshold_cents bigint, excess_cents bigint, multiplier_bps integer, total_entitlement_cents bigint, status text, closed_by uuid, snapshot jsonb, closed_at timestamptz,
  unique(empresa_id,seller_user_id,period_month,plan_id)
);
create table private.eva_sales_commission_entitlements(empresa_id uuid,seller_user_id uuid,period_month date,plan_id uuid,plan_version integer,production_cents bigint,excess_cents bigint,multiplier_bps integer,entitlement_cents bigint,settlement_receivable_count integer,status text,snapshot jsonb,contract_id uuid,source_first_payment_id uuid,first_payment_at timestamptz,contract_production_cents bigint,contract_excess_cents bigint,production_sequence integer);
create table public.eva_finance_receivables(payment_id uuid,source_contract_id uuid,status text,reversed_at timestamptz,available_at timestamptz,created_at timestamptz);
create table public.eva_finance_payments(id uuid primary key,paid_at timestamptz,created_at timestamptz);
create function private.eva_sales_accrue_settlement_for_payment(uuid) returns jsonb language sql as $$ select '{"accrued":false}'::jsonb $$;
grant usage on schema public, private, auth to authenticated;
grant select on all tables in schema public, private to authenticated;
`);
await sql(migration);

const empresa = "00000000-0000-4000-8000-000000000701";
const seller = "00000000-0000-4000-8000-000000000702";
const manager = "00000000-0000-4000-8000-000000000703";
const removedSeller = "00000000-0000-4000-8000-000000000704";
const plan = "00000000-0000-4000-8000-000000000705";
const closing = "00000000-0000-4000-8000-000000000706";
const month = "2026-01-01";
const auth = (user) => `set role authenticated; set request.jwt.claim.sub='${user}';`;
const denied = (statement, user, expression) =>
  assert.rejects(sql(`${auth(user)} ${statement}`), expression);

await sql(`
insert into public.crm_empresas(id,active) values('${empresa}',true);
insert into public.crm_empresa_members(empresa_id,user_id,active) values
  ('${empresa}','${seller}',true),('${empresa}','${manager}',true),('${empresa}','${removedSeller}',false);
insert into private.capability_fixture values
  ('${empresa}','${seller}','goals.manage'),('${empresa}','${manager}','finance.management.manage'),('${empresa}','${manager}','finance.management.read'),('${empresa}','${removedSeller}','finance.management.manage');
insert into private.eva_sales_compensation_plans values('${plan}','${empresa}',1,'new_paid_mrr',10000,1000000,500000,500,'active','2026-01-01',null);
insert into private.eva_sales_seller_profiles values('${empresa}','${seller}','${plan}',true),('${empresa}','${removedSeller}','${plan}',true);
insert into private.eva_sales_period_closings(id,empresa_id,seller_user_id,period_month,plan_id,plan_version,production_metric,total_production_cents,threshold_cents,excess_cents,multiplier_bps,total_entitlement_cents,status,closed_by,snapshot)
values('${closing}','${empresa}','${seller}','${month}','${plan}',1,'new_paid_mrr',0,1000000,0,0,0,'closed','${manager}','{}');
`);

await denied(
  `select public.eva_sales_close_seller_period('${empresa}','${seller}','${month}','${plan}','attempt');`,
  seller,
  /Sem permissao para fechamento de comissao/,
);
await denied(
  `select public.eva_sales_preview_seller_period('${empresa}','${removedSeller}','${month}','${plan}');`,
  removedSeller,
  /Sem acesso ao preview de comissao/,
);
await denied(
  `select public.eva_sales_close_seller_period('${empresa}','${seller}','${month}','${plan}','removed receipt');`,
  removedSeller,
  /Sem permissao para fechamento de comissao/,
);
assert.match(
  await sql(
    `${auth(manager)} select public.eva_sales_close_seller_period('${empresa}','${seller}','${month}','${plan}','legitimate receipt')::text;`,
  ),
  /"alreadyClosed": true/,
  "financial manager retains an already-closed receipt without creating a new entitlement",
);
assert.match(
  await sql(
    `${auth(seller)} select public.eva_sales_preview_seller_period('${empresa}','${seller}','${month}','${plan}')::text;`,
  ),
  /"sellerUserId"/,
  "active member retains self preview",
);
assert.match(
  await sql(
    `${auth(manager)} select public.eva_sales_preview_seller_period('${empresa}','${seller}','${month}','${plan}')::text;`,
  ),
  /"sellerUserId"/,
  "active financial reader retains preview of another seller",
);

console.log(
  JSON.stringify(
    {
      ok: true,
      container,
      database,
      migration: matches[0],
      checks: [
        "goals-only close denied",
        "removed self-preview denied",
        "removed finance-capability actor cannot read an already-closed receipt",
        "finance manager alreadyClosed receipt preserved",
        "active self and financial-reader previews preserved",
      ],
      effects: "no receivable, entitlement, provider, or external effect created",
    },
    null,
    2,
  ),
);
