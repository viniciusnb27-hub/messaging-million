import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

// Isolated PostgreSQL proof only: no network, ports, bind mounts, providers or production data.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-email-membership-20260905";
const database = `email_membership_fixture_${process.pid}`;
const docker = process.env.EMAIL_MEMBERSHIP_FIXTURE_DOCKER || "docker";
const migration = await readFile(
  path.join(
    root,
    "supabase/migrations/20260905162219_eva_email_campaign_membership_preproduction.sql",
  ),
  "utf8",
);
const run = (args, input = "") =>
  new Promise((resolve, reject) => {
    const child = spawn(docker, args, { stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (chunk) => (stdout += chunk));
    child.stderr.on("data", (chunk) => (stderr += chunk));
    child.on("error", reject);
    child.on("close", (code) =>
      code === 0 ? resolve(stdout.trim()) : reject(new Error(`docker exit ${code}: ${stderr}`)),
    );
    child.stdin.end(input);
  });
const sql = (input, db = database) =>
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
    input,
  );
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
assert.equal(
  await sql(`select count(*) from pg_database where datname='${database}'`, "postgres"),
  "0",
);
await sql(`create database ${database}`, "postgres");

await sql(`
  do $$ begin
    if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
    if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role; end if;
  end $$;
  create schema auth;
  create extension if not exists pgcrypto;
  create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid$$;
  create function auth.role() returns text language sql stable as $$select nullif(current_setting('request.jwt.claim.role', true), '')$$;
  create table public.crm_empresa_members(empresa_id uuid not null, user_id uuid not null, role text not null default 'seller', active boolean not null default true, primary key(empresa_id,user_id));
  create table public.email_campaigns(
    id uuid primary key, empresa_id uuid not null, user_id uuid not null, approval_status text not null default 'approved', status text not null default 'draft', category text not null default 'transactional', topic text not null default 'marketing', scheduled_at timestamptz, rate_per_minute integer not null default 60, started_at timestamptz, completed_at timestamptz, error_message text
  );
  create table public.email_campaign_recipients(id uuid primary key default gen_random_uuid(), campaign_id uuid not null, email text not null check (email <> 'rollback-db@example.test'), name text, phone text, ddd text, state text, macro_region text, custom_vars jsonb, status text not null default 'pending', created_at timestamptz not null default now(), consented_at timestamptz, consent_source text, lead_id uuid, unique(campaign_id,email));
  create table public.email_delivery_outbox(
    id uuid primary key default gen_random_uuid(), user_id uuid not null, campaign_id uuid, recipient_id uuid, category text not null default 'transactional', recipient_email text not null default 'fixture@example.test', idempotency_key text unique, status text not null default 'pending', next_attempt_at timestamptz, claimed_at timestamptz, claim_token uuid, attempt_count integer not null default 0, last_attempt_at timestamptz, last_error text, accepted_at timestamptz, unique(campaign_id,recipient_id)
  );
  create table public.crm_contact_suppressions(empresa_id uuid, active boolean, channel text, lead_id uuid);
  create table public.crm_lead_identities(empresa_id uuid, lead_id uuid, kind text, canonical_value text);
  create table public.email_suppressions(user_id uuid, email text);
  create table public.email_subscriptions(user_id uuid, email text, topic text, status text, consent_source text, consented_at timestamptz, unique(user_id,email,topic));
  grant usage on schema public, auth to authenticated;
  grant usage on schema public, auth to service_role;
  grant select on all tables in schema public to authenticated;
  ${migration}
`);

const empresa = "00000000-0000-4000-8000-000000000901";
const otherEmpresa = "00000000-0000-4000-8000-000000000902";
const owner = "00000000-0000-4000-8000-000000000903";
const other = "00000000-0000-4000-8000-000000000904";
const campaign = "00000000-0000-4000-8000-000000000905";
const outbox = "00000000-0000-4000-8000-000000000906";
const report = "00000000-0000-4000-8000-000000000907";
const recipient = "00000000-0000-4000-8000-000000000908";
const auth = (user = owner) => `set role authenticated; set request.jwt.claim.sub='${user}';`;
const service = `set role service_role; set request.jwt.claim.role='service_role'; set request.jwt.claim.sub='';`;
const denied = (statement, prefix = auth()) =>
  assert.rejects(sql(`${prefix} ${statement}`), /not found/);
const importRows = `[{"email":"import@example.test","name":"Import","phone":"5511999999999","ddd":"11","state":"SP","macro_region":"Sudeste","custom_vars":{"source":"fixture"},"consent_source":"fixture","consented_at":"2026-09-05T00:00:00.000Z","campaign_id":"00000000-0000-4000-8000-000000000902"}]`;
const scenarios = [];
await sql(`
  insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${empresa}','${owner}',true),('${otherEmpresa}','${other}',true);
  insert into public.email_campaigns(id,empresa_id,user_id,status,approval_status) values ('${campaign}','${empresa}','${owner}','draft','approved');
  insert into public.email_campaign_recipients(id,campaign_id,email,status) values ('${recipient}','${campaign}','fixture@example.test','pending');
  insert into public.email_delivery_outbox(id,user_id,campaign_id,status,idempotency_key) values ('${outbox}','${owner}','${campaign}','delivery_unknown','campaign-outbox'),('${report}','${owner}',null,'delivery_unknown','report-outbox');
`);

// Active owner: all three direct RPCs remain available.
assert.equal(
  await sql(`${auth()} select (public.start_email_campaign('${campaign}')).status`),
  "running",
);
assert.equal(
  await sql(`select status from public.email_campaign_recipients where id='${recipient}'`),
  "queued",
);
assert.equal(
  await sql(
    `select count(*) from public.email_delivery_outbox where campaign_id='${campaign}' and recipient_id='${recipient}' and status='pending'`,
  ),
  "1",
);
assert.equal(
  await sql(`${auth()} select (public.control_email_campaign('${campaign}','cancel')).status`),
  "cancelled",
);
assert.equal(
  await sql(`${auth()} select (public.resolve_email_delivery('${outbox}','retry')).status`),
  "pending",
);
assert.equal(
  await sql(`${auth()} select (public.resolve_email_delivery('${report}','mark_accepted')).status`),
  "accepted",
);
scenarios.push("active-campaign-actions-and-report");

// Import is service-only but retains the owner and current tenant membership atomically.
await sql(
  `update public.email_campaigns set category='marketing', topic='fixture', status='draft' where id='${campaign}'; insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${empresa}','${owner}',true) on conflict (empresa_id,user_id) do update set active=true;`,
);
assert.equal(
  await sql(
    `${service} select (public.eva_import_email_campaign_recipients('${campaign}','${owner}','${importRows}'::jsonb)->>'inserted')`,
  ),
  "1",
);
assert.equal(
  await sql(
    `select count(*) from public.email_campaign_recipients where campaign_id='${campaign}' and email='import@example.test'`,
  ),
  "1",
);
assert.equal(
  await sql(
    `select status from public.email_subscriptions where user_id='${owner}' and email='import@example.test' and topic='fixture'`,
  ),
  "subscribed",
);
scenarios.push("active-atomic-import");
await assert.rejects(
  sql(
    `${auth()} select public.eva_import_email_campaign_recipients('${campaign}','${owner}','${importRows}'::jsonb)`,
  ),
  /permission denied for function eva_import_email_campaign_recipients/,
);
scenarios.push("import-service-only");
await assert.rejects(
  sql(
    `set request.jwt.claim.role=''; select public.eva_import_email_campaign_recipients('${campaign}','${owner}','${importRows}'::jsonb)`,
  ),
  /service_role_required/,
);
scenarios.push("import-missing-role-fails-closed");
await sql(
  `update public.crm_empresa_members set active=false where empresa_id='${empresa}' and user_id='${owner}'`,
);
await denied(
  `select public.eva_import_email_campaign_recipients('${campaign}','${owner}','${importRows}'::jsonb)`,
  service,
);
scenarios.push("import-inactive-owner-denied");
await sql(
  `update public.crm_empresa_members set active=true where empresa_id='${empresa}' and user_id='${owner}'`,
);
await denied(
  `select public.eva_import_email_campaign_recipients('${campaign}','${other}','${importRows}'::jsonb)`,
  service,
);
scenarios.push("import-nonowner-denied");
await assert.rejects(
  sql(
    `${service} select public.eva_import_email_campaign_recipients('${campaign}','${owner}','[{"email":"rollback@example.test","consent_source":"","consented_at":null}]'::jsonb)`,
  ),
  /marketing_consent_required/,
);
assert.equal(
  await sql(
    `select count(*) from public.email_campaign_recipients where campaign_id='${campaign}' and email='rollback@example.test'`,
  ),
  "0",
);
assert.equal(
  await sql(
    `select count(*) from public.email_subscriptions where user_id='${owner}' and email='rollback@example.test'`,
  ),
  "0",
);
scenarios.push("import-marketing-consent-denied");
await assert.rejects(
  sql(
    `${service} select public.eva_import_email_campaign_recipients('${campaign}','${owner}','[{"email":"rollback-db@example.test","consent_source":"fixture","consented_at":"2026-09-05T00:00:00.000Z"}]'::jsonb)`,
  ),
  /check constraint/,
);
assert.equal(
  await sql(
    `select count(*) from public.email_campaign_recipients where campaign_id='${campaign}' and email='rollback-db@example.test'`,
  ),
  "0",
);
assert.equal(
  await sql(
    `select count(*) from public.email_subscriptions where user_id='${owner}' and email='rollback-db@example.test'`,
  ),
  "0",
);
scenarios.push("import-transaction-rolls-back-subscription-and-recipient");

// Each invalid membership state fails before a state or delivery mutation.
for (const [label, setup, caller] of [
  [
    "inactive",
    `insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${empresa}','${owner}',false)`,
    auth(),
  ],
  ["absent", null, auth()],
  [
    "wrong-company",
    `insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${otherEmpresa}','${owner}',true)`,
    auth(),
  ],
  [
    "nonowner-active",
    `insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${empresa}','${other}',true)`,
    auth(other),
  ],
  [
    "null-jwt",
    `insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${empresa}','${owner}',true)`,
    "set role authenticated; set request.jwt.claim.sub='';",
  ],
]) {
  await sql(
    `update public.email_campaigns set status='draft', error_message=null where id='${campaign}'; update public.email_delivery_outbox set status='delivery_unknown', accepted_at=null where id='${outbox}';`,
  );
  await sql(
    `delete from public.crm_empresa_members where user_id in ('${owner}','${other}'); ${setup ?? ""}`,
  );
  await denied(`select public.start_email_campaign('${campaign}')`, caller);
  assert.equal(
    await sql(`select status from public.email_campaigns where id='${campaign}'`),
    "draft",
    `${label} start mutation`,
  );
  await sql(`update public.email_campaigns set status='running' where id='${campaign}'`);
  await denied(`select public.control_email_campaign('${campaign}','pause')`, caller);
  assert.equal(
    await sql(`select status from public.email_campaigns where id='${campaign}'`),
    "running",
    `${label} control mutation`,
  );
  await denied(`select public.resolve_email_delivery('${outbox}','mark_accepted')`, caller);
  assert.equal(
    await sql(`select status from public.email_delivery_outbox where id='${outbox}'`),
    "delivery_unknown",
    `${label} resolve mutation`,
  );
  scenarios.push(`campaign-actions-${label}-denied`);
}

// Reports intentionally retain their legacy owner-only path when no campaign exists.
await sql(
  `update public.email_delivery_outbox set status='delivery_unknown', accepted_at=null where id='${report}'; delete from public.crm_empresa_members where user_id='${owner}';`,
);
assert.equal(
  await sql(`${auth()} select (public.resolve_email_delivery('${report}','mark_accepted')).status`),
  "accepted",
);
scenarios.push("report-preserved-without-membership");

// Cancel holds the campaign lock first; resolve then waits for that same lock
// before taking the outbox lock, so the opposing commands cannot deadlock.
const concurrent = "00000000-0000-4000-8000-000000000909";
const cancelSession = "eva-email-membership-cancel-lock";
await sql(
  `insert into public.crm_empresa_members(empresa_id,user_id,active) values ('${empresa}','${owner}',true) on conflict (empresa_id,user_id) do update set active=true; update public.email_campaigns set status='running' where id='${campaign}'; insert into public.email_delivery_outbox(id,user_id,campaign_id,status,idempotency_key) values ('${concurrent}','${owner}','${campaign}','pending','concurrent-outbox');`,
);
const cancel = sql(
  // Fixture setup takes the same lock as the SECURITY DEFINER body; do not
  // grant direct UPDATE to authenticated merely to arrange this interleaving.
  `set request.jwt.claim.sub='${owner}'; begin; set statement_timeout='5s'; set application_name='${cancelSession}'; select id from public.email_campaigns where id='${campaign}' for update; select pg_sleep(1); select public.control_email_campaign('${campaign}','cancel'); commit;`,
);
let sleeping = false;
for (let attempt = 0; attempt < 20; attempt += 1) {
  if (
    (await sql(
      `select count(*) from pg_stat_activity where application_name='${cancelSession}' and wait_event='PgSleep'`,
      "postgres",
    )) === "1"
  ) {
    sleeping = true;
    break;
  }
  await new Promise((resolve) => setTimeout(resolve, 25));
}
assert.equal(
  sleeping,
  true,
  "cancel transaction must hold the campaign lock before resolve starts",
);
await assert.rejects(
  sql(
    `${auth()} set statement_timeout='5s'; select public.resolve_email_delivery('${concurrent}','cancel')`,
  ),
  /email delivery cannot be resolved from its current status/,
);
await cancel;
scenarios.push("cancel-resolve-lock-order-no-deadlock");

console.log(JSON.stringify({ scenarios, database, container }));
