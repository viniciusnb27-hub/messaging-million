import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

// Isolated PostgreSQL fixture for dispatch authorization. It has no network,
// provider configuration, production data, or queue execution.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-campaign-dispatch-20260905";
const database = `campaign_dispatch_fixture_${process.pid}`;
const docker = process.env.CAMPAIGN_DISPATCH_FIXTURE_DOCKER || "docker";
const migrationPath = path.join(
  root,
  "supabase/migrations/20260905032903_eva_campaign_dispatch_preproduction.sql",
);
const whatsappCreatorApprovalMigrationPath = path.join(
  root,
  "supabase/migrations/20260907113000_eva_whatsapp_creator_approval.sql",
);
const creatorApprovalAndDefaultConsentMigrationPath = path.join(
  root,
  "supabase/migrations/20260907123000_eva_campaign_creator_approval_and_default_consent.sql",
);
const approvalRemovalMigrationPath = path.join(
  root,
  "supabase/migrations/20260907190000_eva_campaign_dispatch_without_approval.sql",
);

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

const migration = await readFile(migrationPath, "utf8");
const whatsappCreatorApprovalMigration = await readFile(
  whatsappCreatorApprovalMigrationPath,
  "utf8",
);
const creatorApprovalAndDefaultConsentMigration = await readFile(
  creatorApprovalAndDefaultConsentMigrationPath,
  "utf8",
);
const approvalRemovalMigration = await readFile(approvalRemovalMigrationPath, "utf8");
assert.ok(migration.trim(), "dispatch migration must not be empty");
assert.ok(
  whatsappCreatorApprovalMigration.trim(),
  "WhatsApp creator-approval migration must not be empty",
);
assert.ok(approvalRemovalMigration.trim(), "approval-removal migration must not be empty");
assert.equal(
  approvalRemovalMigration.includes("Campaign approval is required before sending"),
  false,
  "the forward migration must not retain approval as a dispatch gate",
);
assert.match(
  approvalRemovalMigration,
  /crm_contact_suppressions[\s\S]*destination_hash[\s\S]*public\.blacklist[\s\S]*eva_reserve_authorized_whatsapp_dispatch[\s\S]*public\.blacklist/,
  "WhatsApp claims and the locked pre-provider reservation must check suppressions and blacklist entries",
);
assert.ok(
  creatorApprovalAndDefaultConsentMigration.trim(),
  "creator-approval and default-consent migration must not be empty",
);
assert.equal(
  await sql(`select count(*) from pg_database where datname='${database}';`, "postgres"),
  "0",
);
await sql(`create database ${database};`, "postgres");

await sql(`
do $$ begin
  if not exists(select from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
  if not exists(select from pg_roles where rolname='service_role') then create role service_role; end if;
end $$;
create schema auth;
create schema private;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
create function auth.role() returns text language sql stable as $$
  select nullif(current_setting('request.jwt.claim.role', true), '')
$$;
create table public.crm_empresas(id uuid primary key, active boolean not null default true);
create table public.crm_empresa_members(
  empresa_id uuid not null, user_id uuid not null, role text not null, active boolean not null default true,
  primary key(empresa_id,user_id)
);
create table public.crm_leads(
  id uuid primary key, empresa_id uuid not null, contact_number text, primary_email text
);
create table public.crm_contact_preferences(
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null, lead_id uuid not null,
  channel text not null, preference text not null default 'unknown', legal_basis text, source text,
  captured_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique(empresa_id, lead_id, channel)
);
create table public.crm_contact_suppressions(
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null, lead_id uuid,
  destination_hash text, channel text not null, reason text not null default 'fixture', active boolean not null default true
);
create table public.blacklist(id uuid primary key default gen_random_uuid(), user_id uuid not null, phone text not null);
create function private.eva_whatsapp_destination_hash(p_destination text) returns text language sql immutable strict as $$
  select lower(regexp_replace(p_destination, '\\D', '', 'g'))
$$;
create table public.blast_campaigns(
  id uuid primary key, empresa_id uuid not null, user_id uuid not null, status text not null,
  approval_status text not null default 'draft', approval_requested_at timestamptz, approved_at timestamptz, approved_by uuid,
  scheduled_at timestamptz, interval_seconds integer not null default 5, error_message text,
  completed_at timestamptz, started_at timestamptz, queue_kernel_enabled boolean not null default false,
  send_timezone text default 'America/Sao_Paulo', send_window_start time default '00:00', send_window_end time default '23:59',
  send_weekdays integer[] default array[0,1,2,3,4,5,6], warmup_enabled boolean not null default false,
  warmup_mode text default 'single', created_at timestamptz not null default now()
);
create table public.email_campaigns(
  id uuid primary key, empresa_id uuid not null, user_id uuid not null, status text not null,
  approval_status text not null default 'draft', approval_requested_at timestamptz, approved_at timestamptz, approved_by uuid,
  category text not null default 'marketing', topic text default 'marketing', scheduled_at timestamptz,
  rate_per_minute integer not null default 60, error_message text, completed_at timestamptz, started_at timestamptz
);
create table public.blast_contacts(
  id uuid primary key, campaign_id uuid not null, status text not null, claim_token uuid, lead_id uuid, phone text,
  next_attempt_at timestamptz, claimed_at timestamptz, attempt_count integer not null default 0, last_attempt_at timestamptz,
  error_message text, warmup_state text default 'ready', warmup_simulated_at timestamptz default now(),
  warmup_added_at timestamptz default now() - interval '25 hours', dispatch_released_at timestamptz
);
create table public.email_campaign_recipients(
  id uuid primary key default gen_random_uuid(), campaign_id uuid not null, lead_id uuid, email text not null,
  status text not null default 'pending', consented_at timestamptz, consent_source text, created_at timestamptz not null default now(),
  unique(campaign_id, id)
);
create table public.crm_lead_identities(empresa_id uuid not null, lead_id uuid not null, kind text not null, canonical_value text not null);
create table public.email_suppressions(user_id uuid not null, email text not null);
create table public.email_subscriptions(user_id uuid not null, email text not null, topic text not null, status text not null, consented_at timestamptz);
create table public.email_delivery_outbox(
  id uuid primary key default gen_random_uuid(), user_id uuid not null, campaign_id uuid, recipient_id uuid,
  category text not null, recipient_email text not null, subject text, html_content text, text_content text,
  idempotency_key text not null unique, status text not null default 'pending', claim_token uuid, next_attempt_at timestamptz,
  unique(campaign_id, recipient_id)
);
create table public.crm_campaign_approvals(
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null, campaign_kind text not null, campaign_id uuid not null,
  status text not null, requested_by uuid, requested_at timestamptz, reviewed_by uuid, reviewed_at timestamptz,
  reason text, created_at timestamptz default now(), updated_at timestamptz default now(),
  unique(empresa_id,campaign_kind,campaign_id)
);
create function private.crm_can_approve_campaign(p_empresa_id uuid) returns boolean language sql stable security definer set search_path=pg_catalog,public,private as $$
  select auth.uid() is not null and exists(
    select 1 from public.crm_empresa_members member
    where member.empresa_id=p_empresa_id and member.user_id=auth.uid() and member.active
      and member.role in ('admin','campaign_approver')
  )
$$;
create function private.eva_external_effect_allowed_internal(p_effect text,p_empresa_id uuid) returns boolean language sql stable security definer set search_path=pg_catalog as $$
  select coalesce(current_setting('campaign_fixture.effect_' || p_effect, true), 'off') = 'on'
$$;
create function public.blast_send_window_open(text,time,time,integer[],timestamptz) returns boolean language sql stable as $$ select true $$;
grant usage on schema public, private, auth to authenticated, service_role;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to service_role;
`);

const empresa = "00000000-0000-4000-8000-000000000801";
const owner = "00000000-0000-4000-8000-000000000802";
const reviewer = "00000000-0000-4000-8000-000000000803";
const blast = "00000000-0000-4000-8000-000000000804";
const email = "00000000-0000-4000-8000-000000000805";
const contact = "00000000-0000-4000-8000-000000000806";
const outbox = "00000000-0000-4000-8000-000000000807";
const worker = "00000000-0000-4000-8000-000000000808";
const existingLead = "00000000-0000-4000-8000-000000000809";
const consentedLead = "00000000-0000-4000-8000-000000000810";
const suppressedLead = "00000000-0000-4000-8000-000000000811";
const optedOutLead = "00000000-0000-4000-8000-000000000812";
const destinationSuppressedLead = "00000000-0000-4000-8000-000000000813";

await sql(
  `insert into public.crm_leads(id,empresa_id,contact_number,primary_email) values('${existingLead}','${empresa}','5511999990000','existing@example.test');`,
);
await sql(migration);
await sql(whatsappCreatorApprovalMigration);
await sql(creatorApprovalAndDefaultConsentMigration);
await sql(approvalRemovalMigration);

const auth = (user, role = "authenticated") =>
  `set role ${role}; set request.jwt.claim.role='${role}'; set request.jwt.claim.sub='${user}';`;
const service = `${auth("00000000-0000-4000-8000-000000000809", "service_role")} set campaign_fixture.effect_whatsapp='on'; set campaign_fixture.effect_email='on';`;
const denied = (statement, prefix, expression) =>
  assert.rejects(sql(`${prefix} ${statement}`), expression);

await sql(`
insert into public.crm_empresas(id,active) values('${empresa}',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
  ('${empresa}','${owner}','admin',true),
  ('${empresa}','${reviewer}','campaign_approver',true);
insert into public.blast_campaigns(id,empresa_id,user_id,status) values('${blast}','${empresa}','${owner}','running');
insert into public.email_campaigns(id,empresa_id,user_id,status) values('${email}','${empresa}','${owner}','running');
insert into public.blast_contacts(id,campaign_id,status,claim_token,lead_id,phone) values('${contact}','${blast}','processing','${worker}','${consentedLead}','5511999990001');
insert into public.email_delivery_outbox(id,user_id,campaign_id,category,recipient_email,idempotency_key,status,claim_token)
  values('${outbox}','${owner}','${email}','test','fixture@example.test','fixture-outbox','sending','${worker}');
insert into public.email_campaign_recipients(id,campaign_id,lead_id,email,status,consented_at,consent_source)
  values('00000000-0000-4000-8000-000000000814','${email}','${consentedLead}','fixture@example.test','pending',now(),'fixture');
insert into public.email_subscriptions(user_id,email,topic,status,consented_at)
  values('${owner}','fixture@example.test','marketing','subscribed',now());
insert into public.crm_leads(id,empresa_id,contact_number,primary_email)
  values('${consentedLead}','${empresa}','5511999990001','fixture@example.test');
insert into public.crm_contact_suppressions(empresa_id,lead_id,channel,active)
  values('${empresa}','${suppressedLead}','all',true);
insert into public.crm_leads(id,empresa_id,contact_number,primary_email)
  values('${suppressedLead}','${empresa}','5511999990002','suppressed@example.test');
insert into public.crm_leads(id,empresa_id,contact_number)
  values('${optedOutLead}','${empresa}','5511999990003');
insert into public.crm_contact_suppressions(empresa_id,destination_hash,channel,active)
  values('${empresa}','5511999990005','whatsapp',true);
insert into public.crm_leads(id,empresa_id,contact_number)
  values('${destinationSuppressedLead}','${empresa}','5511999990005');
update public.crm_contact_preferences
  set preference='opted_out', legal_basis='consent', source='explicit-fixture'
  where lead_id='${optedOutLead}' and channel='whatsapp';
update public.crm_leads set contact_number='5511999990004' where id='${optedOutLead}';
`);

assert.equal(
  await sql(
    `select string_agg(channel || ':' || preference || ':' || legal_basis, ',' order by channel) from public.crm_contact_preferences where lead_id='${existingLead}';`,
  ),
  "email:opted_in:consent,whatsapp:opted_in:consent",
  "forward migration backfills operator-attested campaign consent for existing CRM leads",
);
assert.equal(
  await sql(
    `select string_agg(channel || ':' || preference || ':' || legal_basis, ',' order by channel) from public.crm_contact_preferences where lead_id='${consentedLead}';`,
  ),
  "email:opted_in:consent,whatsapp:opted_in:consent",
  "new CRM lead endpoints receive the operator-attested campaign consent",
);
await sql(
  `update public.crm_contact_preferences set preference='unknown', legal_basis=null where lead_id='${consentedLead}' and channel='email';`,
);
assert.equal(
  await sql(
    `select preference || ':' || legal_basis from public.crm_contact_preferences where lead_id='${consentedLead}' and channel='email';`,
  ),
  "opted_in:consent",
  "unknown cannot replace the default campaign consent",
);
assert.equal(
  await sql(
    `select string_agg(channel || ':' || preference, ',' order by channel) from public.crm_contact_preferences where lead_id='${suppressedLead}';`,
  ),
  "email:opted_out,whatsapp:opted_out",
  "active suppression remains authoritative for newly entered leads",
);
assert.equal(
  await sql(
    `select preference from public.crm_contact_preferences where lead_id='${destinationSuppressedLead}' and channel='whatsapp';`,
  ),
  "opted_out",
  "an active destination-hash suppression remains authoritative for a newly entered WhatsApp lead",
);
assert.equal(
  await sql(
    `select preference from public.crm_contact_preferences where lead_id='${optedOutLead}' and channel='whatsapp';`,
  ),
  "opted_out",
  "an explicit opt-out is never converted back by later lead updates",
);

const authorize = (kind, campaign, delivery) =>
  sql(
    `${service} select (public.eva_campaign_dispatch_authorize('${kind}','${campaign}','${delivery}','${worker}') ->> 'allowed');`,
  );
assert.equal(
  await authorize("whatsapp", blast, contact),
  "true",
  "a running WhatsApp campaign is eligible without a separate approval",
);
assert.equal(
  await authorize("email", email, outbox),
  "true",
  "a running e-mail campaign is eligible without a separate approval",
);

await sql(`update public.blast_campaigns set status='paused' where id='${blast}';`);
assert.equal(
  await sql(`${auth(owner)} select (public.start_blast_campaign('${blast}')).status;`),
  "running",
  "the WhatsApp start command does not require approval",
);
await sql(`update public.email_campaigns set status='paused' where id='${email}';`);
assert.equal(
  await sql(`${auth(owner)} select (public.start_email_campaign('${email}')).status;`),
  "running",
  "the e-mail start command does not require approval",
);

await denied(
  `select public.eva_campaign_dispatch_authorize('whatsapp','${blast}','${contact}','${worker}');`,
  "set role service_role; set request.jwt.claim.role=''; set request.jwt.claim.sub='';",
  /service_role_required/,
);
await denied(
  `select public.eva_enqueue_email_campaign_test('${email}','${owner}','test@example.test','subject','<p>body</p>','body','fixture-test-no-jwt');`,
  "set role service_role; set request.jwt.claim.role=''; set request.jwt.claim.sub='';",
  /service_role_required/,
);

await sql(`update public.blast_campaigns set status='paused' where id='${blast}';`);
assert.equal(
  await authorize("whatsapp", blast, contact),
  "false",
  "paused campaign denies pending claim",
);
await sql(`update public.blast_campaigns set status='running' where id='${blast}';`);

await sql(
  `insert into public.crm_contact_suppressions(empresa_id,lead_id,channel,active) values('${empresa}','${consentedLead}','whatsapp',true);`,
);
await sql(
  `update public.blast_contacts set status='pending', claimed_at=null, next_attempt_at=now() where id='${contact}';`,
);
assert.equal(
  await sql(
    `${service} select count(*) from public.claim_blast_contacts('${blast}',1,'${worker}');`,
  ),
  "0",
  "an active WhatsApp suppression prevents a claim even with the approval gate removed",
);
await sql(
  `update public.crm_contact_suppressions set active=false where lead_id='${consentedLead}';`,
);
await sql(`insert into public.blacklist(user_id,phone) values('${owner}','+55 (11) 99999-0001');`);
assert.equal(
  await sql(
    `${service} select count(*) from public.claim_blast_contacts('${blast}',1,'${worker}');`,
  ),
  "0",
  "a legacy blacklist entry prevents a claim even with the approval gate removed",
);

await sql(
  `update public.crm_empresa_members set active=false where empresa_id='${empresa}' and user_id='${owner}';`,
);
assert.equal(
  await authorize("email", email, outbox),
  "false",
  "removed creator-approver membership blocks e-mail dispatch",
);
await sql(
  `update public.crm_empresa_members set active=true where empresa_id='${empresa}' and user_id='${owner}';`,
);
assert.equal(
  await sql(
    `${service} set campaign_fixture.effect_email='off'; select (public.eva_campaign_dispatch_authorize('email','${email}','${outbox}','${worker}') ->> 'allowed');`,
  ),
  "false",
  "disabled effect blocks e-mail dispatch even for a test outbox",
);
await denied(
  `select public.eva_enqueue_email_campaign_test('${email}','${owner}','test@example.test','subject','<p>body</p>','body','fixture-test-off');`,
  `${service} set campaign_fixture.effect_email='off';`,
  /campaign_dispatch_not_authorized/,
);
const queued = await sql(
  `${service} select (public.eva_enqueue_email_campaign_test('${email}','${owner}','test@example.test','subject','<p>body</p>','body','fixture-test-on') ->> 'status');`,
);
assert.equal(queued, "pending", "authorized test uses server enqueue and remains provider-free");

console.log(
  JSON.stringify(
    {
      ok: true,
      container,
      database,
      migration: path.basename(migrationPath),
      fixtureScope:
        "isolated dispatch authorization, approval-removal and suppression lifecycle; no queue, provider, or production data",
      checks: [
        "WhatsApp and e-mail start commands and running claims do not need a separate approval",
        "active WhatsApp lead suppression and legacy blacklist each prevent a service claim after approval removal",
        "new endpoints default to operator-attested consent while lead and destination suppressions remain opted_out",
        "missing service JWT fails closed",
        "pause, creator membership removal, and effect stop deny stale dispatch",
        "test e-mail enqueue observes the same central effect stop",
      ],
    },
    null,
    2,
  ),
);
