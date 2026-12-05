import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

// Narrow PostgreSQL fixture, not certification of the full EVA schema.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-academy-content-20260905";
const database = `academy_content_fixture_${process.pid}`;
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
assert.ok(
  Object.values(inspection.NetworkSettings.Ports || {}).every((bindings) => !bindings?.length),
);
assert.equal(
  (inspection.Mounts || []).some((mount) => mount.Type === "bind"),
  false,
);

const migration = await readFile(
  path.join(
    root,
    "supabase/migrations/20260905012408_eva_academy_preproduction_content_contract.sql",
  ),
  "utf8",
);
const native = await readFile(
  path.join(root, "supabase/migrations/20260818191800_eva_academy_native.sql"),
  "utf8",
);
const tables = native.slice(
  native.indexOf("create table"),
  native.indexOf("insert into public.eva_command_catalog"),
);
const recalculate = native.slice(
  native.indexOf("create or replace function private.eva_academy_recalculate"),
  native.indexOf("create or replace function public.eva_academy_enroll"),
);
assert.match(database, /^academy_content_fixture_[0-9]+$/);
assert.equal(
  await sql("select count(*) from pg_database where datname='" + database + "';", "postgres"),
  "0",
);
await sql("create database " + database + ";", "postgres");
await sql(
  "do $$ begin if not exists(select from pg_roles where rolname='anon') then create role anon; end if; if not exists(select from pg_roles where rolname='authenticated') then create role authenticated; end if; end $$; create schema auth; create schema private; create table auth.users(id uuid primary key); create table public.crm_empresas(id uuid primary key); create table public.eva_products(id uuid primary key); create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('fixture.actor',true),'')::uuid $$; create function private.eva_is_member(uuid,uuid) returns boolean language sql stable as $$ select $1='00000000-0000-4000-8000-000000000001'::uuid and $2='00000000-0000-4000-8000-000000000002'::uuid and current_setting('fixture.member',true)='yes' $$; create function private.eva_has_capability(uuid,text,uuid) returns boolean language sql stable as $$ select false $$;",
);
await sql(tables + recalculate);
await sql(migration);
await sql(await readFile(path.join(root, "tests/fixtures/academy-content-local.sql"), "utf8"));
console.log(
  JSON.stringify({
    status: "PASS",
    scope:
      "real snapshot/completion + historical recalculate in isolated fixture; not full schema or curriculum certification",
    database,
    container,
  }),
);
