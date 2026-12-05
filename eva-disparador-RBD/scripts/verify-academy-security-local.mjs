import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

// Narrow PostgreSQL security fixture. It is not a full EVA schema or production proof.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-academy-security-20260905";
const database = `academy_security_fixture_${process.pid}`;
const docker = process.env.ACADEMY_FIXTURE_DOCKER || "docker";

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

const native = await readFile(
  path.join(root, "supabase/migrations/20260818191800_eva_academy_native.sql"),
  "utf8",
);
const contentMigration = await readFile(
  path.join(
    root,
    "supabase/migrations/20260905012408_eva_academy_preproduction_content_contract.sql",
  ),
  "utf8",
);
const securityMigration = await readFile(
  path.join(root, "supabase/migrations/20260905014218_eva_academy_security_preproduction.sql"),
  "utf8",
);
const fixture = await readFile(
  path.join(root, "tests/fixtures/academy-security-local.sql"),
  "utf8",
);
const tables = native.slice(
  native.indexOf("create table"),
  native.indexOf("insert into public.eva_command_catalog"),
);
const support = `
do $$ begin
  if not exists(select from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
create schema if not exists auth;
create schema if not exists private;
create table auth.users(id uuid primary key);
create table public.crm_empresas(id uuid primary key, active boolean not null default true);
create table public.crm_empresa_members(
  empresa_id uuid not null,
  user_id uuid not null,
  role text not null default 'member',
  active boolean not null default true,
  primary key (empresa_id,user_id)
);
create table public.eva_products(id uuid primary key);
create table public.eva_event_ledger(
  id bigint generated always as identity primary key,
  empresa_id uuid,
  product_id uuid,
  aggregate_type text,
  aggregate_id uuid,
  event_type text,
  reason_code text,
  payload jsonb,
  actor_user_id uuid
);
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('fixture.actor',true),'')::uuid
$$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;
create or replace function private.eva_is_member(p_empresa_id uuid,p_user_id uuid default auth.uid()) returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null and exists (
    select 1
    from public.crm_empresa_members m
    join public.crm_empresas e on e.id = m.empresa_id
    where m.empresa_id = p_empresa_id
      and m.user_id = p_user_id
      and m.active
      and e.active
  )
$$;
revoke all on function private.eva_is_member(uuid,uuid) from public,anon;
grant execute on function private.eva_is_member(uuid,uuid) to authenticated;
create or replace function private.eva_has_capability(p_empresa_id uuid,p_capability text,p_user_id uuid default auth.uid()) returns boolean
language sql stable as $$ select false $$;
grant usage on schema public,private to authenticated;
`;
assert.match(database, /^academy_security_fixture_[0-9]+$/);
assert.equal(
  await sql("select count(*) from pg_database where datname='" + database + "';", "postgres"),
  "0",
);
await sql("create database " + database + ";", "postgres");
await sql(support + tables);
await sql(
  `alter table public.eva_academy_courses enable row level security;
  alter table public.eva_academy_modules enable row level security;
  alter table public.eva_academy_lessons enable row level security;
  grant select on public.eva_academy_courses to authenticated;
  grant select on public.eva_academy_modules to authenticated;
  grant select on public.eva_academy_lessons to authenticated;
  drop policy if exists eva_academy_courses_read on public.eva_academy_courses;
  create policy eva_academy_courses_read on public.eva_academy_courses
  for select to authenticated
  using (status='PUBLISHED' and empresa_id is not null and private.eva_is_member(empresa_id,auth.uid()));
  do $$ declare t text; begin
    foreach t in array array['eva_academy_courses','eva_academy_modules','eva_academy_lessons','eva_academy_enrollments','eva_academy_lesson_progress','eva_academy_certifications'] loop
      execute format('alter table public.%I enable row level security',t);
      execute format('grant select on public.%I to authenticated',t);
    end loop;
  end $$;\n` +
    contentMigration +
    securityMigration,
);
await sql(fixture);
console.log(
  JSON.stringify({
    status: "PASS",
    scope:
      "suspended/revoked lifecycle and direct draft RLS in an isolated synthetic PostgreSQL fixture",
    database,
    container,
  }),
);
