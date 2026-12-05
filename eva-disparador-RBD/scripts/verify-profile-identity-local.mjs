import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile, readdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

// Narrow PostgreSQL fixture for the profile identity trigger, not a full EVA
// schema or production-identity reconciliation proof.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-profile-identity-20260905";
const database = `profile_identity_fixture_${process.pid}`;
const docker = process.env.PROFILE_IDENTITY_FIXTURE_DOCKER || "docker";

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
  name.endsWith("_eva_profile_identity_preproduction.sql"),
);
assert.equal(matches.length, 1, "Expected exactly one profile identity migration");
const migration = await readFile(path.join(root, "supabase/migrations", matches[0]), "utf8");
assert.ok(migration.trim(), "Migration must not be empty");
assert.equal(
  await sql(`select count(*) from pg_database where datname='${database}';`, "postgres"),
  "0",
  "Fixture database already exists; use a fresh dedicated container",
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
create function auth.role() returns text language sql stable as
$$ select nullif(current_setting('request.jwt.claim.role', true), '') $$;
create table public.profiles (
  id uuid primary key,
  name text,
  email text,
  central_user_id uuid
);
grant select, insert, update on public.profiles to authenticated;
grant all on public.profiles to service_role;
`);
await sql(migration);

const profileId = "00000000-0000-4000-8000-000000000001";
const otherProfileId = "00000000-0000-4000-8000-000000000002";
const centralId = "00000000-0000-4000-8000-000000000101";
const otherCentralId = "00000000-0000-4000-8000-000000000102";
const authenticated = "set role authenticated; set request.jwt.claim.role='authenticated';";
const serviceJwt = "set role service_role; set request.jwt.claim.role='service_role';";
const serviceWithoutJwt = "set role service_role; set request.jwt.claim.role='';";

const denied = async (statement, prefix = authenticated) => {
  await assert.rejects(sql(`${prefix} ${statement}`), /central_user_id_service_role_required/);
};

await denied(
  `insert into public.profiles(id,name,email,central_user_id) values('${profileId}','Attacker','attacker@example.test','${centralId}');`,
);
await sql(
  `${authenticated} insert into public.profiles(id,name,email) values('${profileId}','Ordinary user','ordinary@example.test');`,
);
await denied(`update public.profiles set central_user_id='${centralId}' where id='${profileId}';`);
await denied(
  `update public.profiles set central_user_id='${otherCentralId}' where id='${profileId}';`,
);
await sql(
  `${authenticated} update public.profiles set name='Ordinary renamed', email='renamed@example.test' where id='${profileId}';`,
);
assert.equal(
  await sql(
    `select name || '|' || email || '|' || coalesce(central_user_id::text, '') from public.profiles where id='${profileId}';`,
  ),
  "Ordinary renamed|renamed@example.test|",
  "ordinary presentation edits preserve an unbound mapping",
);

await denied(
  `update public.profiles set central_user_id='${centralId}' where id='${profileId}';`,
  serviceWithoutJwt,
);
await sql(
  `${serviceJwt} update public.profiles set central_user_id='${centralId}' where id='${profileId}';`,
);
await denied(
  `update public.profiles set central_user_id='${otherCentralId}' where id='${profileId}';`,
);
await denied(`update public.profiles set central_user_id=null where id='${profileId}';`);
await sql(
  `${authenticated} update public.profiles set name='Bound user rename' where id='${profileId}';`,
);
assert.equal(
  await sql(
    `select name || '|' || central_user_id::text from public.profiles where id='${profileId}';`,
  ),
  `Bound user rename|${centralId}`,
  "ordinary name edit preserves a bound mapping",
);

await sql(
  `${serviceJwt} insert into public.profiles(id,name,central_user_id) values('${otherProfileId}','Service-bound','${otherCentralId}');`,
);
assert.equal(
  await sql(`select central_user_id::text from public.profiles where id='${otherProfileId}';`),
  otherCentralId,
  "trusted server JWT may establish a new mapping",
);

console.log(
  JSON.stringify(
    {
      ok: true,
      container,
      database,
      migration: matches[0],
      fixtureScope:
        "minimal isolated PostgreSQL trigger contract; not full EVA schema certification",
      checks: [
        "authenticated insert with central mapping denied",
        "authenticated null profile insert allowed",
        "authenticated bind/reassign/unbind denied",
        "service_role without request JWT denied",
        "trusted service JWT bind and insert allowed",
        "ordinary name and email edits preserve mapping",
      ],
    },
    null,
    2,
  ),
);
