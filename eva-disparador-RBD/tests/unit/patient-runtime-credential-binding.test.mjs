import assert from "node:assert/strict";
import fs from "node:fs";
import { test } from "node:test";
import {
  bindingSpec,
  bindingRuntime,
  selectExistingKeys,
  proveBinding,
  runBinding,
  safeBindingError,
  bindRuntimeOnHost,
} from "../../scripts/patient-runtime-credential-binding.mjs";

const env = {
  RELEASE_SHA: "a".repeat(40),
  PATIENT_RUNTIME_BINDING_CONFIRMATION: "BIND_EXISTING_PATIENT_RUNTIME_KEYS",
  BINDING_ACTOR_ID: "11111111-1111-4111-8111-111111111111",
  BINDING_AUTHORIZATION_REFERENCE: "synthetic-human-authorization",
  BINDING_REASON: "synthetic-runtime-binding-test",
  BINDING_RUN_ID: "123-1",
  VPS_HOST: "vps.example.test",
  SUPABASE_ACCESS_TOKEN: "synthetic-management-access",
};
const keys = {
  publicKey: "sb_publishable_" + "a".repeat(40),
  serviceKey: "sb_secret_" + "b".repeat(40),
};
const inventory = [
  { type: "publishable", name: "default", api_key: keys.publicKey },
  { type: "secret", name: "default", api_key: keys.serviceKey },
];
const runtime =
  "# preserve\r\nSUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co\r\nSUPABASE_PUBLISHABLE_KEY=old\r\nVITE_SUPABASE_PUBLISHABLE_KEY=old\r\nSUPABASE_SERVICE_ROLE_KEY=old\r\nOUTBOUND_MESSAGES_ENABLED=false\r\nEVA_PATIENT_AUTH_ENABLED=true\r\nOTHER_SECRET=preserve-exactly\r\n";

function fetcher(calls = []) {
  return async (url, options = {}) => {
    calls.push({ url, options });
    if (url.includes("database/query")) return Response.json([{ authorized: true }]);
    if (url.includes("api-keys")) return Response.json(inventory);
    if (url.endsWith("/auth/v1/settings"))
      return new Response("{}", { status: options.headers.apikey === keys.publicKey ? 200 : 401 });
    if (url.endsWith("/rest/v1/"))
      return new Response("{}", { status: options.headers.apikey === keys.serviceKey ? 200 : 401 });
    assert.equal(options.headers.authorization, undefined);
    assert.deepEqual(JSON.parse(options.body), { purpose: "DIAGNOSTIC_INVALID" });
    return Response.json(
      { ok: false },
      { status: options.headers.apikey === keys.serviceKey ? 400 : 401 },
    );
  };
}

test("authority requires explicit confirmation, release, actor, reference and run", () => {
  assert.equal(bindingSpec(env).releaseSha, env.RELEASE_SHA);
  for (const name of [
    "RELEASE_SHA",
    "PATIENT_RUNTIME_BINDING_CONFIRMATION",
    "BINDING_ACTOR_ID",
    "BINDING_AUTHORIZATION_REFERENCE",
    "BINDING_REASON",
    "BINDING_RUN_ID",
  ])
    assert.throws(() => bindingSpec({ ...env, [name]: "" }));
});

test("binding preserves legacy keys byte-for-byte, adds patient overrides, and rejects bad labels", () => {
  const changed = bindingRuntime(runtime, keys);
  assert.ok(changed.includes(`SUPABASE_PUBLISHABLE_KEY=old\r\n`));
  assert.ok(changed.includes(`VITE_SUPABASE_PUBLISHABLE_KEY=old\r\n`));
  assert.ok(changed.includes(`SUPABASE_SERVICE_ROLE_KEY=old\r\n`));
  assert.ok(
    changed.endsWith(
      `EVA_PATIENT_AUTH_PUBLISHABLE_KEY=${keys.publicKey}\r\nEVA_PATIENT_AUTH_SERVICE_KEY=${keys.serviceKey}\r\n`,
    ),
  );
  assert.equal(bindingRuntime(changed, keys), changed);
  const existing = `${runtime}EVA_PATIENT_AUTH_PUBLISHABLE_KEY=old-public\r\nEVA_PATIENT_AUTH_SERVICE_KEY=old-service\r\n`;
  const replaced = bindingRuntime(existing, keys);
  assert.ok(replaced.includes(`EVA_PATIENT_AUTH_PUBLISHABLE_KEY=${keys.publicKey}\r\n`));
  assert.ok(replaced.includes(`EVA_PATIENT_AUTH_SERVICE_KEY=${keys.serviceKey}\r\n`));
  assert.ok(replaced.includes("SUPABASE_PUBLISHABLE_KEY=old\r\n"));
  assert.ok(replaced.includes("VITE_SUPABASE_PUBLISHABLE_KEY=old\r\n"));
  assert.ok(replaced.includes("SUPABASE_SERVICE_ROLE_KEY=old\r\n"));
  const partial = `${runtime}EVA_PATIENT_AUTH_PUBLISHABLE_KEY=previous-public\r\n`;
  const completed = bindingRuntime(partial, keys);
  assert.ok(completed.includes(`EVA_PATIENT_AUTH_PUBLISHABLE_KEY=${keys.publicKey}\r\n`));
  assert.ok(completed.endsWith(`EVA_PATIENT_AUTH_SERVICE_KEY=${keys.serviceKey}\r\n`));
  const mixed = `${runtime.replace("OTHER_SECRET=preserve-exactly\r\n", "OTHER_SECRET=preserve-exactly\n")}EVA_PATIENT_AUTH_PUBLISHABLE_KEY=previous-public\n`;
  const mixedChanged = bindingRuntime(mixed, keys);
  assert.ok(mixedChanged.includes("OTHER_SECRET=preserve-exactly\n"));
  assert.ok(mixedChanged.includes(`EVA_PATIENT_AUTH_PUBLISHABLE_KEY=${keys.publicKey}\n`));
  assert.ok(mixedChanged.endsWith(`EVA_PATIENT_AUTH_SERVICE_KEY=${keys.serviceKey}\r\n`));
  const noFinalNewline = runtime.replace(/\r\n$/, "");
  assert.ok(
    bindingRuntime(noFinalNewline, keys).endsWith(
      `EVA_PATIENT_AUTH_PUBLISHABLE_KEY=${keys.publicKey}\r\nEVA_PATIENT_AUTH_SERVICE_KEY=${keys.serviceKey}\r\n`,
    ),
  );
  const lfNoFinalNewline = runtime.replaceAll("\r\n", "\n").replace(/\n$/, "");
  assert.ok(
    bindingRuntime(lfNoFinalNewline, keys).endsWith(
      `EVA_PATIENT_AUTH_PUBLISHABLE_KEY=${keys.publicKey}\nEVA_PATIENT_AUTH_SERVICE_KEY=${keys.serviceKey}\n`,
    ),
  );
  assert.throws(() => bindingRuntime(runtime + "SUPABASE_SERVICE_ROLE_KEY=duplicate\n", keys));
  assert.throws(() =>
    bindingRuntime(runtime.replace("SUPABASE_PUBLISHABLE_KEY=old\r\n", ""), keys),
  );
  assert.throws(() =>
    bindingRuntime(runtime.replace("cuzhggjtfamlhdvbzafj", "wrong-project"), keys),
  );
  assert.throws(() => bindingRuntime(runtime, { ...keys, extra: "not allowed" }));
});

test("selection reuses exactly one enabled modern default pair; no legacy fallback or ambiguity", () => {
  assert.deepEqual(selectExistingKeys(inventory), keys);
  assert.throws(() => selectExistingKeys([...inventory, inventory[0]]));
  assert.throws(() =>
    selectExistingKeys([...inventory, { ...inventory[0], api_key: `${keys.publicKey}extra` }]),
  );
  assert.throws(() => selectExistingKeys([{ ...inventory[0], disabled: true }, inventory[1]]));
  assert.throws(() =>
    selectExistingKeys([{ name: "anon", api_key: keys.publicKey }, inventory[1]]),
  );
  assert.throws(() => selectExistingKeys([{ ...inventory[0], name: "other" }, inventory[1]]));
  assert.throws(() => selectExistingKeys([{ ...inventory[0], type: "secret" }, inventory[1]]));
  assert.throws(() =>
    selectExistingKeys([{ ...inventory[0], api_key: "legacy-public" }, inventory[1]]),
  );
  assert.throws(() =>
    selectExistingKeys([inventory[0], { ...inventory[1], api_key: "legacy-secret" }]),
  );
  assert.deepEqual(
    selectExistingKeys([...inventory, { type: "publishable", name: "unused", api_key: "legacy" }]),
    keys,
  );
  assert.deepEqual(selectExistingKeys([...inventory, { ...inventory[0], disabled: true }]), keys);
  for (const invalid of [
    null,
    {},
    [null, inventory[1]],
    [[], inventory[1]],
    [{ ...inventory[0], api_key: null }, inventory[1]],
  ])
    assert.throws(() => selectExistingKeys(invalid));
});

test("credential proof is readonly REST plus invalid purpose authenticated and negative probes", async () => {
  const calls = [];
  await proveBinding(keys, fetcher(calls));
  assert.equal(calls.length, 5);
  assert.equal(calls.filter((call) => call.options.method === "POST").length, 2);
  assert.deepEqual(
    calls
      .filter((call) => call.url.endsWith("/auth/v1/settings"))
      .map((call) => call.options.headers.apikey),
    [keys.publicKey, "diagnostic-invalid-public-key-not-a-key"],
  );
  await assert.rejects(
    proveBinding(keys, async () => new Response("{}", { status: 401 })),
    /public_credential_rejected/,
  );
  await assert.rejects(
    proveBinding(keys, async (url, options) =>
      url.endsWith("/rest/v1/")
        ? new Response("{}")
        : url.endsWith("/auth/v1/settings")
          ? new Response("{}", {
              status: options.headers.apikey === keys.publicKey ? 200 : 401,
            })
          : Response.json({ ok: false }, { status: 401 }),
    ),
    /edge_credential_rejected/,
  );
});

test("transport sends keys only through stdin, keeps management access in runner, allowlists receipt", async () => {
  const result = await runBinding(env, fetcher(), (binary, args, options) => {
    assert.equal(binary, "ssh");
    for (const secret of [...Object.values(keys), env.SUPABASE_ACCESS_TOKEN])
      assert.equal(args.join(" ").includes(secret), false);
    const packet = JSON.parse(options.input);
    assert.deepEqual(packet.keys, keys);
    assert.equal("SUPABASE_ACCESS_TOKEN" in packet.env, false);
    assert.ok(args.includes("StrictHostKeyChecking=yes"));
    assert.ok(args.at(-1).includes("flock -n /opt/evadisparador/production/releases/deploy.lock"));
    return {
      status: 0,
      stdout: JSON.stringify({
        ...bindingSpec(env),
        staged: true,
        changed: true,
        publicAuthCredentialVerified: true,
        publicNegativeProbeVerified: true,
        restCredentialsVerified: true,
        edgeCredentialVerified: true,
        negativeProbeVerified: true,
        runtimeReloadRequired: true,
        realDeliveryProven: false,
        schedulerConfigurationChanged: false,
        remoteSecretsChanged: false,
        providerConfigurationChanged: false,
        arbitrarySecret: "must-not-survive",
      }),
    };
  });
  assert.equal("arbitrarySecret" in result, false);
  for (const secret of [...Object.values(keys), env.SUPABASE_ACCESS_TOKEN])
    assert.equal(JSON.stringify(result).includes(secret), false);
});

test("rejected proof never starts SSH and remote raw errors are redacted", async () => {
  let executed = false;
  await assert.rejects(
    runBinding(
      env,
      async (url) =>
        url.includes("database/query")
          ? Response.json([{ authorized: true }])
          : url.includes("api-keys")
            ? Response.json(inventory)
            : new Response("{}", { status: 401 }),
      () => {
        executed = true;
      },
    ),
    /public_credential_rejected/,
  );
  assert.equal(executed, false);
  assert.equal(safeBindingError("credential-value"), "patient_runtime_binding_remote_failed");
  assert.equal(
    safeBindingError("patient_runtime_binding_edge_credential_rejected\ncredential-value"),
    "patient_runtime_binding_remote_failed",
  );
});

function hostFiles() {
  const file = "/opt/evadisparador/production/runtime.env";
  const files = new Map([[file, runtime]]);
  const writes = [];
  return {
    files,
    writes,
    realpathSync: (value) => value,
    lstatSync: (value) => ({
      uid: process.getuid(),
      mode: value === file ? 0o600 : 0o700,
      nlink: 1,
      isFile: () => value === file,
      isDirectory: () => value !== file,
      isSymbolicLink: () => false,
    }),
    readFileSync: (value) => files.get(value),
    writeFileSync: (value, text, options) => {
      assert.equal(options.mode, 0o600);
      assert.equal(options.flag, "wx");
      assert.equal(files.has(value), false);
      writes.push(value);
      files.set(value, text);
    },
    renameSync: (from, to) => {
      files.set(to, files.get(from));
      files.delete(from);
    },
  };
}

test("host stages only scoped fields after proofs with private exclusive backup and receipt", async () => {
  const filesystem = hostFiles();
  const receipt = await bindRuntimeOnHost({ env, keys }, fetcher(), filesystem);
  assert.equal(receipt.staged, true);
  assert.equal(receipt.realDeliveryProven, false);
  assert.equal(
    filesystem.files.get("/opt/evadisparador/production/runtime.env"),
    bindingRuntime(runtime, keys),
  );
  assert.equal(filesystem.writes.length, 3);
  const backup = filesystem.writes.find((value) => value.endsWith(".backup"));
  assert.equal(filesystem.files.get(backup), runtime);
  assert.equal(
    filesystem.writes.some((value) => value.includes("scheduler.env")),
    false,
  );
  const audit = filesystem.files.get(filesystem.writes.at(-1));
  for (const secret of Object.values(keys)) assert.equal(audit.includes(secret), false);
});

test("host rejects symlink, owner mismatch, hardlinks, wrong modes and duplicate keys before writes", async () => {
  for (const change of [
    { uid: process.getuid() + 1 },
    { mode: 0o644 },
    { nlink: 2 },
    { isSymbolicLink: () => true },
  ]) {
    const filesystem = hostFiles();
    const stat = filesystem.lstatSync;
    filesystem.lstatSync = (value) =>
      value.endsWith("runtime.env") ? { ...stat(value), ...change } : stat(value);
    await assert.rejects(bindRuntimeOnHost({ env, keys }, fetcher(), filesystem));
    assert.equal(filesystem.writes.length, 0);
  }
  const filesystem = hostFiles();
  filesystem.files.set(
    "/opt/evadisparador/production/runtime.env",
    runtime + "SUPABASE_SERVICE_ROLE_KEY=duplicate\n",
  );
  await assert.rejects(
    bindRuntimeOnHost({ env, keys }, fetcher(), filesystem),
    /runtime_duplicate_key/,
  );
  assert.equal(filesystem.writes.length, 0);
});

test("host never writes backup or configuration when preflight fails or file changes", async () => {
  const rejected = hostFiles();
  await assert.rejects(
    bindRuntimeOnHost({ env, keys }, async () => new Response("{}", { status: 401 }), rejected),
    /public_credential_rejected/,
  );
  assert.equal(rejected.writes.length, 0);
  const concurrent = hostFiles();
  const good = fetcher();
  await assert.rejects(
    bindRuntimeOnHost(
      { env, keys },
      async (...args) => {
        concurrent.files.set(
          "/opt/evadisparador/production/runtime.env",
          runtime + "# concurrently changed\n",
        );
        return good(...args);
      },
      concurrent,
    ),
    /runtime_changed_concurrently/,
  );
  assert.equal(concurrent.writes.length, 0);
});

test("inactive or noncanonical actor aborts before reading keys or opening SSH", async () => {
  const calls = [];
  await assert.rejects(
    runBinding(
      env,
      async (url, options) => {
        calls.push(url);
        assert.equal(options.method, "POST");
        assert.deepEqual(JSON.parse(options.body), {
          query: `select coalesce(private.eva_is_c_level_owner('${env.BINDING_ACTOR_ID}'::uuid),false) and coalesce(private.eva_profile_is_active('${env.BINDING_ACTOR_ID}'::uuid),false) and exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null and actor_user_id='${env.BINDING_ACTOR_ID}'::uuid) as authorized`,
          read_only: false,
        });
        return Response.json([{ authorized: false }]);
      },
      () => assert.fail("SSH must not run"),
    ),
    /actor_required/,
  );
  assert.equal(calls.length, 1);
});

test("failed actor lookup and invalid response shapes stop before keys or SSH", async () => {
  for (const [response, expected] of [
    [new Response("private upstream detail", { status: 403 }), /actor_lookup_failed/],
    [Response.json([null]), /actor_required/],
    [Response.json({ authorized: true }), /actor_required/],
    [Response.json([{ authorized: "true" }]), /actor_required/],
    [Response.json([]), /actor_required/],
    [new Response("invalid JSON"), /actor_required/],
  ]) {
    let calls = 0;
    await assert.rejects(
      runBinding(
        env,
        async () => {
          calls += 1;
          return response;
        },
        () => assert.fail("SSH must not run"),
      ),
      expected,
    );
    assert.equal(calls, 1);
  }
  assert.equal(
    safeBindingError("patient_runtime_binding_actor_lookup_failed"),
    "patient_runtime_binding_actor_lookup_failed",
  );
});

test("malformed or injected actor UUID is rejected before any Management call", async () => {
  for (const actor of ["not-a-uuid", `${env.BINDING_ACTOR_ID}'::uuid); select 1; --`])
    await assert.rejects(
      runBinding(
        { ...env, BINDING_ACTOR_ID: actor },
        () => assert.fail("Management must not run"),
        () => assert.fail("SSH must not run"),
      ),
      /actor_required/,
    );
});

test("workflow has exact main and successful CI before secret access and no unrelated mutation inputs", () => {
  const workflow = fs.readFileSync(
    new URL("../../.github/workflows/patient-runtime-credential-binding.yml", import.meta.url),
    "utf8",
  );
  assert.ok(workflow.includes("environment: production"));
  assert.ok(workflow.includes("if: github.ref == 'refs/heads/main'"));
  assert.ok(workflow.includes("git rev-parse origin/main"));
  assert.ok(workflow.includes('.conclusion == "success"'));
  assert.ok(
    workflow.indexOf('.conclusion == "success"') < workflow.indexOf("import {bindingSpec}"),
  );
  assert.ok(
    workflow.indexOf("terminal successful CI") < workflow.indexOf("SUPABASE_ACCESS_TOKEN:"),
  );
  for (const forbidden of [
    "rotate_scheduler_secret",
    "apply_migrations",
    "deploy_edge_functions",
    "activate_patient_registration",
    "supabase secrets set",
  ])
    assert.equal(workflow.includes(forbidden), false);
});
