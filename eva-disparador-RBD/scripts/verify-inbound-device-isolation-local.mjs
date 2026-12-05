import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile, readdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const container = "eva-inbound-device-security-20260905";
const database = `inbound_device_fixture_${process.pid}`;
const docker = process.env.INBOUND_DEVICE_FIXTURE_DOCKER || "docker";
const run = (args, input = "") =>
  new Promise((resolve, reject) => {
    const child = spawn(docker, args, { stdio: ["pipe", "pipe", "pipe"] });
    let out = "";
    let err = "";
    child.stdout.on("data", (v) => (out += v));
    child.stderr.on("data", (v) => (err += v));
    child.on("error", reject);
    child.on("close", (code) =>
      code === 0 ? resolve(out.trim()) : reject(new Error(`docker exit ${code}: ${err}`)),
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
assert.equal(inspection.State.Running, true);
assert.equal(inspection.HostConfig.NetworkMode, "none");
assert.equal(Object.keys(inspection.HostConfig.PortBindings || {}).length, 0);
assert.equal(
  (inspection.Mounts || []).some((m) => m.Type === "bind"),
  false,
);
const names = await readdir(path.join(root, "supabase/migrations"));
const matches = names.filter((n) => n.endsWith("_eva_inbound_device_preproduction.sql"));
assert.equal(matches.length, 1);
const migration = await readFile(path.join(root, "supabase/migrations", matches[0]), "utf8");
await sql(`create database ${database};`, "postgres");
await sql(await readFile(path.join(root, "tests/fixtures/inbound-device-isolation.sql"), "utf8"));
await sql(migration);
const d1 = "00000000-0000-4000-8000-000000000001",
  d2 = "00000000-0000-4000-8000-000000000002",
  c1 = "00000000-0000-4000-8000-000000000011",
  c2 = "00000000-0000-4000-8000-000000000012";
await sql(
  `insert into public.messages(conversation_id,role,evolution_message_id) values('${c1}','user','same-id'),('${c2}','user','same-id'),('${c1}','assistant','same-id');`,
);
await assert.rejects(
  sql(
    `insert into public.messages(conversation_id,role,evolution_message_id) values('${c1}','user','same-id');`,
  ),
  /duplicate key/,
);
await sql(
  `insert into public.messages(conversation_id,role,evolution_message_id,source_device_id) values('${c1}','user','derived-id','${d2}');`,
);
assert.equal(
  await sql(
    `select source_device_id::text from public.messages where evolution_message_id='derived-id';`,
  ),
  d1,
);
await assert.rejects(
  sql(`update public.conversations set device_id='${d2}' where id='${c1}';`),
  /duplicate key/,
);
await sql(
  `delete from public.messages where conversation_id='${c2}' and role='user' and evolution_message_id='same-id';`,
);
await sql(`update public.conversations set device_id='${d2}' where id='${c1}';`);
assert.equal(
  await sql(
    `select count(*) from public.messages where conversation_id='${c1}' and source_device_id='${d2}';`,
  ),
  "3",
);
await sql(`delete from public.devices where id='${d2}';`);
assert.equal(
  await sql(`select count(*) from public.messages where source_device_id is null;`),
  "3",
);
console.log(
  JSON.stringify(
    {
      ok: true,
      checks: [
        "same inbound id allowed across devices",
        "same-device same-role duplicate denied",
        "assistant echo separated",
        "source device derived",
        "conflicting transfer denied",
        "legitimate transfer refreshes cache",
        "device removal preserves historical messages with null derived source",
      ],
    },
    null,
    2,
  ),
);
