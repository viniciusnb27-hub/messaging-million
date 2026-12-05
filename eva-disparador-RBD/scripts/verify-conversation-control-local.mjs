import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";

// Minimal local PostgreSQL proof of the actual trigger and governed RPCs.
// No provider, full-schema certification, or production access occurs here.
const container = "eva-conversation-security-20260905";
const database = `conversation_control_fixture_${process.pid}`;
const docker = process.env.CONVERSATION_FIXTURE_DOCKER || "docker";
const run = (args, input = "") =>
  new Promise((resolve, reject) => {
    const child = spawn(docker, args, { stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (part) => (stdout += part));
    child.stderr.on("data", (part) => (stderr += part));
    child.on("error", reject);
    child.on("close", (code) => (code === 0 ? resolve(stdout.trim()) : reject(new Error(stderr))));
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
  await sql(`select count(*) from pg_database where datname='${database}';`, "postgres"),
  "0",
);
await sql(`create database ${database};`, "postgres");
await sql(`
do $$ begin
  if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
  if not exists(select from pg_roles where rolname='service_role') then create role service_role; end if;
end $$;
create schema auth;
create schema private;
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
create function auth.role() returns text language sql stable as $$ select nullif(current_setting('request.jwt.claim.role',true),'') $$;
create table public.conversations(id uuid primary key, empresa_id uuid, device_id uuid, agent_paused boolean, paused_by text, contact_name text);
create table public.eva_conversation_control_receipts(
  id uuid primary key default gen_random_uuid(), empresa_id uuid, conversation_id uuid, human_owner_id uuid,
  control_mode text, reason_code text, summary text, outcome_code text, next_action text, customer_expectation text,
  idempotency_key text, created_at timestamptz default now(), unique(empresa_id,conversation_id,idempotency_key)
);
create table public.eva_event_ledger(empresa_id uuid, aggregate_type text, aggregate_id uuid, event_type text, reason_code text, payload jsonb, actor_user_id uuid);
create function private.user_can_access_device(uuid,uuid) returns boolean language sql stable as $$ select $1 is not null and $2 is not null $$;
grant usage on schema public, auth, private to authenticated,service_role;
grant select,update on public.conversations to authenticated,service_role;
`);
const authority = await readFile(
  new URL(
    "../supabase/migrations/20260901220000_seller_supervisor_forward_scope_and_conversation_control.sql",
    import.meta.url,
  ),
  "utf8",
);
for (const name of [
  "private.eva_guard_conversation_control_write",
  "public.eva_conversation_takeover",
  "public.eva_conversation_return_to_ai",
]) {
  const start = authority.indexOf(`create or replace function ${name}(`);
  const end = authority.indexOf("\n$$;", start);
  assert.ok(start >= 0 && end > start, `Missing actual function ${name}`);
  await sql(authority.slice(start, end + "\n$$;".length));
}
await sql(
  `create trigger eva_guard_conversation_control_write before update of agent_paused,paused_by on public.conversations for each row execute function private.eva_guard_conversation_control_write();`,
);
const id = "10000000-0000-4000-8000-000000000001";
const company = "10000000-0000-4000-8000-000000000002";
const device = "10000000-0000-4000-8000-000000000003";
const actor = "10000000-0000-4000-8000-000000000004";
const other = "10000000-0000-4000-8000-000000000005";
await sql(
  `insert into public.conversations values('${id}','${company}','${device}',false,'none','Synthetic');`,
);
const auth = (user = actor) =>
  `set role authenticated; set request.jwt.claim.sub='${user}'; set request.jwt.claim.role='authenticated';`;
// Reproduce the actual NULL bug on a fresh connection before applying the fix.
await sql(
  `${auth()} update public.conversations set agent_paused=true,paused_by='human' where id='${id}';`,
);
assert.equal(await sql(`select agent_paused from public.conversations where id='${id}';`), "t");
await sql(
  `set request.jwt.claim.role='service_role'; update public.conversations set agent_paused=false,paused_by='none' where id='${id}';`,
);
await sql(
  await readFile(
    new URL(
      "../supabase/migrations/20260905021949_eva_conversation_control_preproduction.sql",
      import.meta.url,
    ),
    "utf8",
  ),
);
await assert.rejects(
  sql(
    `${auth()} update public.conversations set agent_paused=true,paused_by='human' where id='${id}';`,
  ),
  /Conversation control must use governed command/,
);
await assert.rejects(
  sql(
    `set role authenticated; update public.conversations set agent_paused=true where id='${id}';`,
  ),
  /Conversation control must use governed command/,
);
await sql(
  `${auth()} update public.conversations set contact_name='Renamed synthetic' where id='${id}';`,
);
const takeover = JSON.parse(
  await sql(
    `${auth()} select public.eva_conversation_takeover('${id}',null,'Synthetic takeover','fixture-takeover');`,
  ),
);
assert.equal(takeover.controlMode, "HUMAN");
await assert.rejects(
  sql(
    `${auth(other)} select public.eva_conversation_return_to_ai('${id}','Summary','DONE','Next',null,'wrong-owner');`,
  ),
  /Only the current human owner/,
);
const returned = JSON.parse(
  await sql(
    `${auth()} select public.eva_conversation_return_to_ai('${id}','Summary','DONE','Next',null,'fixture-return');`,
  ),
);
assert.equal(returned.controlMode, "AI");
assert.equal(await sql(`select count(*) from public.eva_event_ledger;`), "2");
await assert.rejects(
  sql(`${auth()} update public.conversations set agent_paused=true where id='${id}';`),
  /Conversation control must use governed command/,
);
await sql(
  `set role service_role; set request.jwt.claim.role='service_role'; update public.conversations set agent_paused=true,paused_by='ai' where id='${id}';`,
);
assert.equal(
  await sql(
    `select agent_paused||'|'||paused_by||'|'||contact_name from public.conversations where id='${id}';`,
  ),
  "true|ai|Renamed synthetic",
);
console.log(
  JSON.stringify(
    {
      ok: true,
      container,
      database,
      checks: [
        "old NULL bypass reproduced",
        "fresh-session direct write denied",
        "missing JWT denied",
        "ordinary name edit allowed",
        "real takeover and return RPC allowed with two events",
        "different owner return denied",
        "transaction marker does not leak",
        "service JWT allowed",
      ],
      scope: "minimal trigger/RPC fixture, not full-schema certification",
    },
    null,
    2,
  ),
);
