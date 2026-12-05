import { readFileSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { resolve } from "node:path";

const docker = process.env.DOCKER_BIN || "/Users/edersonromualdodacostajunior/.docker/bin/docker";
const name = `eva-dispatch-closure-${process.pid}`;
const migration = readFileSync(
  resolve(process.cwd(), "supabase/migrations/20260906161624_eva_closure_dispatch_optout.sql"),
  "utf8",
);
const globalMigration = readFileSync(
  resolve(
    process.cwd(),
    "supabase/migrations/20260906173514_eva_whatsapp_global_dispatch_prepared.sql",
  ),
  "utf8",
);
const atomicMigration = readFileSync(
  resolve(
    process.cwd(),
    "supabase/migrations/20260905144808_eva_dispatch_reservation_atomic_preproduction.sql",
  ),
  "utf8",
);
const originalDestination = readFileSync(
  resolve(
    process.cwd(),
    "supabase/migrations/20260811195600_whatsapp_outbound_destination_guard.sql",
  ),
  "utf8",
);
const canonicalHelpers = originalDestination.slice(
  originalDestination.indexOf(
    "create or replace function private.eva_canonical_whatsapp_destination",
  ),
  originalDestination.indexOf(
    "create or replace function private.eva_whatsapp_destination_allowed_internal",
  ),
);

function run(args, input) {
  const result = spawnSync(docker, args, { encoding: "utf8", input });
  if (result.status !== 0) throw new Error(`${args.join(" ")}\n${result.stderr || result.stdout}`);
  return result.stdout.trim();
}

function psql(sql) {
  return run(["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres"], sql);
}

function runAsync(args, input) {
  return new Promise((resolvePromise, reject) => {
    const child = spawn(docker, args);
    let stderr = "";
    child.stderr.on("data", (chunk) => (stderr += chunk));
    child.on("error", reject);
    child.on("close", (status) => {
      if (status === 0) resolvePromise();
      else reject(new Error(`${args.join(" ")}\n${stderr}`));
    });
    child.stdin.end(input);
  });
}

const bootstrap = `
create schema extensions;
create extension pgcrypto with schema extensions;
create schema auth;
create schema private;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('fixture.actor', true), '')::uuid $$;
create function auth.role() returns text language sql stable as $$ select coalesce(nullif(current_setting('fixture.role', true), ''), 'service_role') $$;
create role anon; create role authenticated; create role service_role;
create table public.crm_empresas (id uuid primary key);
create table public.conversations (id uuid primary key, empresa_id uuid not null references public.crm_empresas(id));
create table public.crm_leads (id uuid primary key);
create table public.crm_lead_identities (empresa_id uuid not null, lead_id uuid not null, kind text not null, canonical_value text not null);
create table public.crm_contact_preferences (empresa_id uuid not null, lead_id uuid not null, channel text not null, preference text not null, source text, captured_at timestamptz, updated_at timestamptz, unique (empresa_id, lead_id, channel));
create table public.crm_contact_suppressions (id uuid primary key default gen_random_uuid(), empresa_id uuid not null, lead_id uuid, channel text not null, reason text not null, source text, active boolean not null default true, cnpj_digits text, destination_hash text);
create unique index crm_contact_suppressions_external_unique on public.crm_contact_suppressions (empresa_id, channel, active, cnpj_digits, destination_hash) where lead_id is null;
create unique index crm_contact_suppressions_lead_unique on public.crm_contact_suppressions (empresa_id, lead_id, channel, active) where lead_id is not null;
create table public.crm_empresa_members (empresa_id uuid not null, user_id uuid not null, active boolean not null default true);
create table public.blast_campaigns (id uuid primary key, empresa_id uuid not null references public.crm_empresas(id), user_id uuid, approval_status text, status text, error_message text, scheduled_at timestamptz, interval_seconds integer, started_at timestamptz, completed_at timestamptz);
create table public.blast_contacts (id uuid primary key default gen_random_uuid(), campaign_id uuid not null references public.blast_campaigns(id), phone text not null, status text not null default 'pending', sent_at timestamptz, claimed_at timestamptz, claim_token uuid, next_attempt_at timestamptz, error_message text, metadata jsonb);
create table public.email_campaigns (id uuid primary key, empresa_id uuid not null references public.crm_empresas(id), user_id uuid);
create table public.email_delivery_outbox (id uuid primary key default gen_random_uuid(), user_id uuid, campaign_id uuid references public.email_campaigns(id), status text, accepted_at timestamptz, claimed_at timestamptz, claim_token uuid, next_attempt_at timestamptz, last_error text);
create table public.message_delivery_outbox (id uuid primary key default gen_random_uuid(), source text not null check (source in ('agent','followup','appointment_reminder','transfer','clinic_activation','seller_distribution')), idempotency_key text);
`;

try {
  run([
    "run",
    "--name",
    name,
    "--network",
    "none",
    "--rm",
    "-d",
    "-e",
    "POSTGRES_HOST_AUTH_METHOD=trust",
    "postgres:17",
    "-c",
    "fsync=off",
  ]);
  for (let attempt = 0; attempt < 30; attempt += 1) {
    if (
      spawnSync(docker, ["exec", name, "pg_isready", "-h", "127.0.0.1", "-U", "postgres"])
        .status === 0
    )
      break;
    if (attempt === 29) throw new Error("PostgreSQL fixture did not become ready");
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 200);
  }
  psql(bootstrap);
  psql(migration);
  psql(`
    alter table public.blast_campaigns add column queue_kernel_enabled boolean not null default false;
    create table private.eva_external_effect_controls(effect text primary key,mode text,global_allowed boolean);
    insert into private.eva_external_effect_controls values('whatsapp','enabled',true);
    create function private.eva_external_effect_allowed_internal(text,uuid) returns boolean language sql stable as $$ select exists(select 1 from private.eva_external_effect_controls where effect=$1 and mode<>'disabled') $$;
    create table private.eva_whatsapp_destination_allowlist(empresa_id uuid,campaign_id uuid,destination_hash text,active boolean,max_attempts integer,used_attempts integer,expires_at timestamptz,last_attempt_key uuid,last_used_at timestamptz,updated_at timestamptz);
    create function public.eva_campaign_dispatch_authorize(text,uuid,uuid,uuid) returns jsonb language sql stable as $$ select jsonb_build_object('allowed', coalesce(current_setting('fixture.authorized',true),'false')='true') $$;
    ${canonicalHelpers}
  `);
  psql(globalMigration);
  psql(atomicMigration);
  psql(`
    insert into public.crm_empresas values ('11111111-1111-1111-1111-111111111111');
    insert into public.conversations values ('22222222-2222-2222-2222-222222222222','11111111-1111-1111-1111-111111111111');
    insert into public.blast_campaigns values ('33333333-3333-3333-3333-333333333333','11111111-1111-1111-1111-111111111111');
    insert into public.blast_contacts (campaign_id,phone,status,next_attempt_at) values
      ('33333333-3333-3333-3333-333333333333','5511987654321','pending',now()),
      ('33333333-3333-3333-3333-333333333333','5511987654321','processing',now());
  `);
  const command = `select public.eva_record_inbound_optout('11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','5511987654321','Solicitação de não receber comunicações.','fixture','aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');`;
  await Promise.all([
    runAsync(["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres"], command),
    runAsync(["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres"], command),
  ]);
  const result = run([
    "exec",
    name,
    "psql",
    "-U",
    "postgres",
    "-tAc",
    "select (select count(*) from public.crm_contact_optout_audit)=1 and (select count(*) from public.crm_contact_suppressions where active and channel='all')=1 and (select count(*) from public.blast_contacts where status in ('pending','processing'))=0 and (select count(*) from public.blast_contacts where status='cancelled')=2 and has_function_privilege('service_role','public.eva_record_inbound_optout(uuid,uuid,text,text,text,text)','execute') and not has_function_privilege('authenticated','public.eva_record_inbound_optout(uuid,uuid,text,text,text,text)','execute');",
  ]);
  if (result !== "t") throw new Error(`Dispatch closure fixture assertion failed: ${result}`);
  psql(`
    select set_config('fixture.actor','44444444-4444-4444-4444-444444444444',false);
    update public.blast_campaigns set user_id=auth.uid(), approval_status='approved', status='draft', interval_seconds=10;
    do $$ begin
      begin perform public.start_blast_campaign('33333333-3333-3333-3333-333333333333');
        raise exception 'ASSERT: nonmember start allowed';
      exception when others then if sqlerrm like 'ASSERT:%' then raise; end if; end;
    end $$;
    insert into public.crm_empresa_members values ('11111111-1111-1111-1111-111111111111',auth.uid(),true);
    insert into public.blast_contacts (id,campaign_id,phone,status) values ('55555555-5555-5555-5555-555555555555','33333333-3333-3333-3333-333333333333','5511999990000','pending');
    select public.start_blast_campaign('33333333-3333-3333-3333-333333333333');
    update public.blast_contacts set status='delivery_unknown' where id='55555555-5555-5555-5555-555555555555';
    insert into public.email_campaigns values ('66666666-6666-6666-6666-666666666666','11111111-1111-1111-1111-111111111111',auth.uid());
    insert into public.email_delivery_outbox (id,user_id,campaign_id,status) values ('77777777-7777-7777-7777-777777777777',auth.uid(),'66666666-6666-6666-6666-666666666666','delivery_unknown');
    do $$ declare action text; begin
      foreach action in array array['mark_sent','retry'] loop
        begin perform public.resolve_blast_contact('55555555-5555-5555-5555-555555555555',action); raise exception 'ASSERT: unsafe blast resolution allowed';
        exception when invalid_parameter_value then null; end;
      end loop;
      foreach action in array array['mark_accepted','retry'] loop
        begin perform public.resolve_email_delivery('77777777-7777-7777-7777-777777777777',action); raise exception 'ASSERT: unsafe email resolution allowed';
        exception when invalid_parameter_value then null; end;
      end loop;
    end $$;
    update public.crm_empresa_members set active=false;
    do $$ begin
      begin perform public.resolve_blast_contact('55555555-5555-5555-5555-555555555555','cancel'); raise exception 'ASSERT: revoked blast actor allowed'; exception when no_data_found then null; end;
      begin perform public.resolve_email_delivery('77777777-7777-7777-7777-777777777777','cancel'); raise exception 'ASSERT: revoked email actor allowed'; exception when no_data_found then null; end;
    end $$;
    update public.crm_empresa_members set active=true;
    select public.resolve_blast_contact('55555555-5555-5555-5555-555555555555','cancel');
    select public.resolve_email_delivery('77777777-7777-7777-7777-777777777777','cancel');
    do $$ begin
      if not exists(select 1 from public.blast_contacts where id='55555555-5555-5555-5555-555555555555' and status='cancelled' and sent_at is null)
        or not exists(select 1 from public.email_delivery_outbox where id='77777777-7777-7777-7777-777777777777' and status='cancelled' and accepted_at is null)
      then raise exception 'ASSERT: cancellation fabricated delivery proof'; end if;
    end $$;
  `);
  console.log("PASS: isolated opt-out replay cancels claimable contacts with no provider network.");
  console.log(
    "PASS: active membership gates campaign start and resolution; UNKNOWN cannot be marked delivered or retried.",
  );
  psql(`
    create function pg_temp.check_true(value boolean) returns void language plpgsql as $$ begin if value is distinct from true then raise exception 'ASSERT: dispatch mode invariant failed'; end if; end $$;
    update public.blast_campaigns set status='running';
    select pg_temp.check_true(not private.eva_whatsapp_destination_allowed_internal('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000'));
    select pg_temp.check_true(not public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','88888888-8888-8888-8888-888888888888'));
    select pg_temp.check_true(not public.eva_whatsapp_destination_reservation_valid('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','88888888-8888-8888-8888-888888888888'));
    -- Enable only this disposable, network-isolated synthetic fixture.
    update private.eva_whatsapp_global_dispatch_policy set enabled=true;
    select pg_temp.check_true(private.eva_whatsapp_destination_allowed_internal('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000'));
    select pg_temp.check_true(public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','88888888-8888-8888-8888-888888888888'));
    select pg_temp.check_true(not public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','88888888-8888-8888-8888-888888888888'));
    select pg_temp.check_true(public.eva_whatsapp_destination_reservation_valid('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','(11) 99999-0000','88888888-8888-8888-8888-888888888888'));
    select pg_temp.check_true(not public.eva_whatsapp_destination_reservation_valid('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990001','88888888-8888-8888-8888-888888888888'));
    select pg_temp.check_true(not private.eva_whatsapp_destination_allowed_internal('99999999-9999-9999-9999-999999999999','33333333-3333-3333-3333-333333333333','5511999990000'));
    select pg_temp.check_true(not private.eva_whatsapp_destination_allowed_internal('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333',null));
    update private.eva_whatsapp_global_dispatch_policy set enabled=false;
    select pg_temp.check_true(not public.eva_whatsapp_destination_reservation_valid('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','88888888-8888-8888-8888-888888888888'));
    update private.eva_whatsapp_global_dispatch_policy set enabled=true;
    update private.eva_external_effect_controls set mode='disabled';
    select pg_temp.check_true(not public.eva_whatsapp_destination_reservation_valid('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','88888888-8888-8888-8888-888888888888'));
    update private.eva_external_effect_controls set mode='allowlist';
    select pg_temp.check_true(not public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','99999999-9999-9999-9999-999999999999'));
    insert into private.eva_whatsapp_destination_allowlist values('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333',private.eva_whatsapp_destination_hash('5511999990000'),true,1,0,now()+interval '1 hour',null,null,null);
    select pg_temp.check_true(public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','99999999-9999-9999-9999-999999999999'));
    select pg_temp.check_true(public.eva_whatsapp_destination_reservation_valid('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','99999999-9999-9999-9999-999999999999'));
    select pg_temp.check_true(not public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','99999999-9999-9999-9999-999999999999'));
    update private.eva_external_effect_controls set mode='enabled';
    update public.blast_contacts set status='processing',claim_token='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' where id='55555555-5555-5555-5555-555555555555';
    select pg_temp.check_true((public.eva_reserve_authorized_whatsapp_dispatch('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','55555555-5555-5555-5555-555555555555','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','5511999990000','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')->>'allowed')='false');
    select pg_temp.check_true(not exists(select 1 from private.eva_whatsapp_global_dispatch_reservations where attempt_key='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'));
    select set_config('fixture.role','authenticated',false);
    do $$ begin
      begin perform public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000',gen_random_uuid()); raise exception 'ASSERT: browser reservation allowed'; exception when insufficient_privilege then null; end;
    end $$;
    select pg_temp.check_true(not has_table_privilege('service_role','private.eva_whatsapp_global_dispatch_policy','update'));
  `);
  const globalRace = `select public.eva_reserve_whatsapp_destination('11111111-1111-1111-1111-111111111111','33333333-3333-3333-3333-333333333333','5511999990000','cccccccc-cccc-cccc-cccc-cccccccccccc');`;
  await Promise.all([
    runAsync(["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres"], globalRace),
    runAsync(["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres"], globalRace),
  ]);
  const raceCount = run([
    "exec",
    name,
    "psql",
    "-U",
    "postgres",
    "-tAc",
    "select count(*) from private.eva_whatsapp_global_dispatch_reservations where attempt_key='cccccccc-cccc-cccc-cccc-cccccccccccc'",
  ]);
  if (raceCount !== "1") throw new Error("Global attempt was not uniquely reserved");
  console.log(
    "PASS: global mode defaults off; isolated opt-in, canonical binding, mode revocation, allowlist cap, atomic rollback and concurrent attempt deduplication.",
  );
} finally {
  spawnSync(docker, ["rm", "-f", name], { stdio: "ignore" });
}
