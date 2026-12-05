import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";

// Isolated transaction proof, not full-schema or provider certification.
// Uses real reservation/hash/claim functions; external effect and approval inputs
// are controlled fixture helpers. Never connects to a linked Supabase project.
const container = "eva-dispatch-reservation-20260905";
const database = `dispatch_reservation_fixture_${process.pid}`;
const docker = process.env.DISPATCH_RESERVATION_FIXTURE_DOCKER || "docker";
function run(args, input = "") {
  return new Promise((resolve, reject) => {
    const child = spawn(docker, args, { stdio: ["pipe", "pipe", "pipe"] });
    let out = "",
      err = "";
    child.stdout.on("data", (value) => (out += value));
    child.stderr.on("data", (value) => (err += value));
    child.on("error", reject);
    child.on("close", (code) => (code === 0 ? resolve(out.trim()) : reject(new Error(err))));
    child.stdin.end(input);
  });
}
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

const guard = readFileSync(
  "supabase/migrations/20260811195600_whatsapp_outbound_destination_guard.sql",
  "utf8",
);
const campaign = readFileSync(
  "supabase/migrations/20260905032903_eva_campaign_dispatch_preproduction.sql",
  "utf8",
);
function extract(source, name) {
  const start = source.indexOf(`create or replace function ${name}(`);
  assert.ok(start >= 0, name);
  const end = source.indexOf("$$;", start);
  assert.ok(end > start, name);
  return source.slice(start, end + 3);
}
await sql(`
do $$ begin
  if not exists(select from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
  if not exists(select from pg_roles where rolname='service_role') then create role service_role; end if;
end $$;
create schema private;
create schema auth;
create schema extensions;
create extension pgcrypto with schema extensions;
create function auth.role() returns text language sql stable as $$select nullif(current_setting('request.jwt.claim.role',true),'')$$;
create table auth.users(id uuid primary key);
create table public.crm_empresas(id uuid primary key);
create table public.blast_campaigns(id uuid primary key, empresa_id uuid, status text, queue_kernel_enabled boolean default false);
create table public.blast_contacts(id uuid primary key, campaign_id uuid, phone text, status text, claim_token uuid);
create table private.eva_external_effect_controls(effect text, mode text, global_allowed boolean);
insert into private.eva_external_effect_controls values('whatsapp','allowlist',false);
create function private.eva_external_effect_allowed_internal(text,uuid) returns boolean language sql stable as $$select true$$;
create function private.eva_campaign_dispatch_ready(text,uuid) returns jsonb language plpgsql as $$begin
 if current_setting('fixture.dispatch_decision',true) = 'error' then raise exception 'fixture_failure'; end if;
 return jsonb_build_object('allowed', current_setting('fixture.dispatch_decision',true) = 'allow');
end$$;
${guard.slice(guard.indexOf("create table"), guard.indexOf("create or replace function"))}
${["private.eva_canonical_whatsapp_destination", "private.eva_whatsapp_destination_hash", "private.eva_whatsapp_destination_allowed_internal", "public.eva_reserve_whatsapp_destination", "public.eva_whatsapp_destination_reservation_valid"].map((name) => extract(guard, name)).join("\n")}
${extract(campaign, "public.eva_campaign_dispatch_authorize")}
${readFileSync("supabase/migrations/20260905144808_eva_dispatch_reservation_atomic_preproduction.sql", "utf8")}
`);

const company = "00000000-0000-4000-8000-000000000001";
const campaignId = "00000000-0000-4000-8000-000000000002";
const contactId = "00000000-0000-4000-8000-000000000003";
const claim = "00000000-0000-4000-8000-000000000004";
const attempt = "00000000-0000-4000-8000-000000000005";
const previous = "00000000-0000-4000-8000-000000000006";
const call = (claimToken = claim, destination = "5511999999999", empresa = company) =>
  `public.eva_reserve_authorized_whatsapp_dispatch('${empresa}','${campaignId}','${contactId}','${claimToken}','${destination}','${attempt}')`;
await sql(`
insert into public.crm_empresas values('${company}');
insert into public.blast_campaigns(id,empresa_id,status) values('${campaignId}','${company}','running');
insert into public.blast_contacts values('${contactId}','${campaignId}','5511999999999','processing','${claim}');
insert into private.eva_whatsapp_destination_allowlist(empresa_id,campaign_id,destination_hash,expires_at,reason,last_attempt_key)
values('${company}','${campaignId}',private.eva_whatsapp_destination_hash('5511999999999'),now()+interval '1 day','isolated fixture','${previous}');
`);
let passed = 0;
for (const mode of ["deny", "error"]) {
  const result = JSON.parse(
    await sql(
      `set request.jwt.claim.role='service_role';set fixture.dispatch_decision='${mode}';select ${call()};`,
    ),
  );
  assert.equal(result.allowed, false);
  assert.equal(
    await sql("select used_attempts from private.eva_whatsapp_destination_allowlist"),
    "0",
  );
  assert.equal(
    await sql("select last_attempt_key from private.eva_whatsapp_destination_allowlist"),
    previous,
  );
  passed++;
}
await sql("update public.blast_campaigns set queue_kernel_enabled=true");
assert.equal(
  JSON.parse(
    await sql(
      `set request.jwt.claim.role='service_role';set fixture.dispatch_decision='allow';select ${call()};`,
    ),
  ).allowed,
  false,
);
assert.equal(
  await sql("select used_attempts from private.eva_whatsapp_destination_allowlist"),
  "0",
);
passed++;
await sql("update public.blast_campaigns set queue_kernel_enabled=false");
for (const expression of [
  call(previous),
  call(claim, "5511888888888"),
  call(claim, "5511999999999", previous),
]) {
  assert.equal(
    JSON.parse(
      await sql(
        `set request.jwt.claim.role='service_role';set fixture.dispatch_decision='allow';select ${expression};`,
      ),
    ).allowed,
    false,
  );
  assert.equal(
    await sql("select used_attempts from private.eva_whatsapp_destination_allowlist"),
    "0",
  );
  passed++;
}
await assert.rejects(
  sql(`set fixture.dispatch_decision='allow';select ${call()};`),
  /service_role_required/,
);
const signature = "public.eva_reserve_authorized_whatsapp_dispatch(uuid,uuid,uuid,uuid,text,uuid)";
assert.equal(
  await sql(
    `select has_function_privilege('anon','${signature}','execute'),has_function_privilege('authenticated','${signature}','execute'),has_function_privilege('service_role','${signature}','execute')`,
  ),
  "f|f|t",
);
passed++;
assert.equal(
  JSON.parse(
    await sql(
      `set request.jwt.claim.role='service_role';set fixture.dispatch_decision='allow';select ${call()};`,
    ),
  ).allowed,
  true,
);
assert.equal(
  await sql("select used_attempts from private.eva_whatsapp_destination_allowlist"),
  "1",
);
assert.equal(
  await sql("select last_attempt_key from private.eva_whatsapp_destination_allowlist"),
  attempt,
);
passed++;
assert.equal(
  JSON.parse(
    await sql(
      `set request.jwt.claim.role='service_role';set fixture.dispatch_decision='allow';select ${call()};`,
    ),
  ).allowed,
  false,
);
assert.equal(
  await sql("select used_attempts from private.eva_whatsapp_destination_allowlist"),
  "1",
);
passed++;
console.log(
  `DISPATCH_RESERVATION_POSTGRES_PASS:${passed}; no providers; isolated database ${database}`,
);
