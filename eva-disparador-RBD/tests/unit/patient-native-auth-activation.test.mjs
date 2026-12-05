import assert from "node:assert/strict";
import { createHash, createHmac, randomBytes } from "node:crypto";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import {
  nativeAuthRemoteErrorCode,
  nativeAuthRemoteFailure,
  nativeAuthRemoteRequest,
} from "../../scripts/patient-native-auth-remote.mjs";
import {
  activateNativeAuthFromRuntimeFile,
  nativeAuthActivationSpec,
  prepareOrEnablePatientNativeAuth,
  runtimeValues,
  updateRuntime,
} from "../../scripts/patient-native-auth-activation.mjs";

const functions = [
  "eva-patient-auth-send-sms",
  "eva-patient-self-registration-complete",
  "eva-clinic-emergency-session",
  "eva-clinic-catalog",
  "eva-clinic-appointment",
];
const migration = "20261004045830";
const projectUrl = "https://cuzhggjtfamlhdvbzafj.supabase.co";

function syntheticSecret(size = 32) {
  return randomBytes(size).toString("base64url");
}

function validCertification(overrides = {}) {
  return {
    releaseSha: "a".repeat(40),
    ci: "success",
    migration,
    nativeProtocolVerified: true,
    consentedSmokeApproved: true,
    edgeFunctions: [...functions],
    ...overrides,
  };
}

function validEnv(overrides = {}) {
  const mode = overrides.PATIENT_NATIVE_AUTH_MODE ?? "prepare";
  return {
    PATIENT_NATIVE_AUTH_MODE: mode,
    PATIENT_NATIVE_AUTH_CONFIRMATION:
      mode === "prepare" ? "PREPARE_PATIENT_NATIVE_AUTH" : "ENABLE_PATIENT_NATIVE_AUTH",
    RELEASE_SHA: "a".repeat(40),
    PATIENT_NATIVE_AUTH_ACTOR_ID: "a1111111-1111-4111-8111-111111111111",
    PATIENT_NATIVE_AUTH_AUTHORIZATION_REFERENCE: "synthetic-approval-reference",
    PATIENT_NATIVE_AUTH_CERTIFICATION: JSON.stringify(validCertification()),
    SUPABASE_ACCESS_TOKEN: "synthetic-management-access-token",
    PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT: JSON.stringify({
      releaseSha: "a".repeat(40),
      scope: "patient_native_auth",
      functions: functions.map((slug) => ({ slug, id: `synthetic-${slug}`, version: 7 })),
    }),
    ...overrides,
  };
}

test("remote activation uses the existing runtime owner without sudo and carries secrets only in pinned SSH stdin", () => {
  const env = validEnv({
    VPS_HOST: "synthetic.example.invalid",
    VPS_PORT: "22",
    UNRELATED_SECRET: syntheticSecret(),
  });
  const request = nativeAuthRemoteRequest(env, "synthetic approved helper source");
  assert.ok(request.args.includes("BatchMode=yes"));
  assert.ok(request.args.includes("HostKeyAlias=eva-production"));
  assert.ok(request.args.includes("StrictHostKeyChecking=yes"));
  assert.ok(request.args.includes("ederson.junior@synthetic.example.invalid"));
  assert.match(request.args.at(-1), /^node --input-type=module -e /);
  assert.doesNotMatch(request.args.join(" "), /\bsudo\b/);
  assert.ok(!request.args.join(" ").includes(env.SUPABASE_ACCESS_TOKEN));
  const packet = JSON.parse(request.input);
  assert.equal(packet.env.SUPABASE_ACCESS_TOKEN, env.SUPABASE_ACCESS_TOKEN);
  assert.equal(packet.env.UNRELATED_SECRET, undefined);
  assert.equal(packet.env.PATIENT_NATIVE_AUTH_RUNTIME_ENV, undefined);
  assert.equal(Buffer.from(packet.source, "base64").toString(), "synthetic approved helper source");
  assert.throws(() => nativeAuthRemoteRequest({ ...env, VPS_HOST: "host;bad" }, "source"));
  assert.throws(() =>
    nativeAuthRemoteRequest({ ...env, PATIENT_NATIVE_AUTH_CONFIRMATION: "" }, "source"),
  );
});

test("remote stdin loader parses safely and executes only the provided certified module", () => {
  const env = validEnv({ VPS_HOST: "synthetic.example.invalid" });
  const request = nativeAuthRemoteRequest(
    env,
    "export async function activateNativeAuthFromRuntimeFile(env){return {releaseSha:env.RELEASE_SHA,prepared:true}};",
  );
  // Replace only the executable location, never remove an elevation prefix:
  // this regression must fail if the transport starts depending on sudo again.
  assert.match(request.args.at(-1), /^node --input-type=module -e /);
  const command = request.args.at(-1).replace(/^node /, `${JSON.stringify(process.execPath)} `);
  const result = spawnSync("sh", ["-c", command], { input: request.input, encoding: "utf8" });
  assert.equal(result.status, 0, "synthetic loader must execute without exposing stderr");
  assert.deepEqual(JSON.parse(result.stdout), { releaseSha: env.RELEASE_SHA, prepared: true });
  assert.ok(!result.stdout.includes(env.SUPABASE_ACCESS_TOKEN));
});

test("remote diagnostics preserve every static helper code and bounded HTTP status only", () => {
  const source = readFileSync("scripts/patient-native-auth-activation.mjs", "utf8");
  const codes = [...source.matchAll(/fail\("([a-z_]+)"\)/g)].map(
    (match) => `patient_native_auth_${match[1]}`,
  );
  assert.ok(codes.length >= 26);
  for (const code of codes) {
    for (const ending of ["", "\n", "\r\n"])
      assert.equal(nativeAuthRemoteErrorCode(code + ending), code);
  }
  for (const status of [100, 199, 200, 400, 401, 403, 429, 500, 599]) {
    const code = `patient_native_auth_upstream_http_${status}`;
    assert.equal(nativeAuthRemoteErrorCode(code), code);
  }
});

test("remote diagnostics redact unknown, mixed, malformed and token-shaped stderr entirely", () => {
  const token = syntheticSecret();
  const code = "patient_native_auth_hook_secret_recovery_required";
  for (const value of [
    undefined,
    "",
    token,
    `patient_native_auth_${token.toLowerCase()}`,
    `${code}_${token}`,
    `${code}\n${token}`,
    `${token}\n${code}\n`,
    `Warning: SSH message\n${code}\n`,
    `${code}\n${code}\n`,
    `${code}\n\n`,
    ` ${code}`,
    `${code} `,
    `\u001b[31m${code}`,
    `${code}\r`,
    "patient_native_auth_upstream_http_099",
    "patient_native_auth_upstream_http_600",
    "patient_native_auth_upstream_http_4010",
    "patient_native_auth_upstream_http_403\u2028",
    "patient_native_auth_upstream_http_403\u2029",
  ]) {
    const safe = nativeAuthRemoteErrorCode(value);
    assert.equal(safe, "patient_native_auth_remote_failed");
    assert.ok(!safe.includes(token));
  }
  assert.equal(
    nativeAuthRemoteFailure({ error: { code: "ETIMEDOUT", message: token }, stderr: code }),
    "patient_native_auth_remote_timeout",
  );
  for (const result of [
    { error: { code: "ENOENT", message: token }, stderr: code },
    { error: { code: "ENOBUFS", message: token }, stderr: code },
    { signal: "SIGTERM", stderr: code },
    { status: 255, stderr: `ssh: ${token}` },
  ])
    assert.equal(nativeAuthRemoteFailure(result), "patient_native_auth_remote_failed");
});

test("the actual remote loader emits only enumerated errors, never arbitrary helper text", () => {
  const env = validEnv({ VPS_HOST: "synthetic.example.invalid" });
  const known = "patient_native_auth_function_inventory_incomplete";
  for (const [message, expected] of [
    [known, known],
    [`patient_native_auth_${syntheticSecret().toLowerCase()}`, "patient_native_auth_remote_failed"],
    [`${known}\n${env.SUPABASE_ACCESS_TOKEN}`, "patient_native_auth_remote_failed"],
  ]) {
    const request = nativeAuthRemoteRequest(
      env,
      `export async function activateNativeAuthFromRuntimeFile(){throw new Error(${JSON.stringify(message)})}`,
    );
    const command = request.args.at(-1).replace(/^node /, `${JSON.stringify(process.execPath)} `);
    const result = spawnSync("sh", ["-c", command], { input: request.input, encoding: "utf8" });
    assert.equal(result.status, 1);
    assert.equal(result.stdout, "");
    assert.equal(result.stderr, `${expected}\n`);
    assert.ok(!result.stderr.includes(env.SUPABASE_ACCESS_TOKEN));
  }
});

test("CLI catch retains safe SSH errors while suppressing stderr, stdout and process error secrets", () => {
  const env = validEnv({ VPS_HOST: "synthetic.example.invalid" });
  const token = env.SUPABASE_ACCESS_TOKEN;
  const code = "patient_native_auth_hook_secret_recovery_required";
  const remoteUrl = new URL("../../scripts/patient-native-auth-remote.mjs", import.meta.url);
  // Replace only the SSH child in an isolated process; no network or runtime-file writes.
  const harness = `
    import childProcess from 'node:child_process';
    import {syncBuiltinESMExports} from 'node:module';
    import {fileURLToPath} from 'node:url';
    childProcess.spawnSync=()=>JSON.parse(process.env.SYNTHETIC_SSH_RESULT);
    syncBuiltinESMExports();
    process.argv[1]=fileURLToPath(${JSON.stringify(remoteUrl.href)});
    await import(${JSON.stringify(remoteUrl.href)});
  `;
  for (const [result, expected] of [
    [{ status: 1, stderr: `${code}\n` }, code],
    [
      { status: 1, stderr: "patient_native_auth_upstream_http_403\n" },
      "patient_native_auth_upstream_http_403",
    ],
    [{ status: 1, stderr: `${code}\n${token}` }, "patient_native_auth_remote_failed"],
    [{ status: 255, stderr: `ssh: ${token}` }, "patient_native_auth_remote_failed"],
    [
      { status: null, error: { code: "ETIMEDOUT", message: token } },
      "patient_native_auth_remote_timeout",
    ],
  ]) {
    const execution = spawnSync(process.execPath, ["--input-type=module", "--eval", harness], {
      env: { ...env, SYNTHETIC_SSH_RESULT: JSON.stringify({ stdout: token, ...result }) },
      encoding: "utf8",
    });
    assert.equal(execution.status, 1);
    assert.equal(execution.stdout, "");
    assert.equal(execution.stderr, `${expected}\n`);
    assert.ok(!execution.stderr.includes(token));
  }
});

test("native activation workflow binds protected operation to CI proof artifact and exact source digests", () => {
  const workflow = readFileSync(
    new URL("../../.github/workflows/patient-native-auth.yml", import.meta.url),
    "utf8",
  );
  assert.match(workflow, /environment: production/);
  assert.match(workflow, /group: eva-production/);
  assert.match(workflow, /actions\/download-artifact@v4/);
  assert.match(workflow, /run-id: \$\{\{ steps\.certified\.outputs\.run_id \}\}/);
  assert.match(workflow, /p\.testSha256!==hash/);
  assert.match(workflow, /p\.migrationSha256!==hash/);
  assert.ok(
    workflow.indexOf("Require exact native protocol receipt") <
      workflow.indexOf("SUPABASE_ACCESS_TOKEN:"),
  );
  assert.ok(!workflow.includes("nativeProtocolVerified: true"));
  assert.match(workflow, /patient-native-edge-proof/);
  assert.match(workflow, /p\.manifestSha256!==digest/);
  assert.match(workflow, /https:\/\/app\.mobimedical\.com\.br\/releasez/);
  assert.ok(!workflow.includes("https://app.mobimedical.com.br/readyz"));
  assert.match(workflow, /r\.headers\.get\("x-eva-release"\)!==process\.env\.RELEASE_SHA/);
});

test("native deployment, receipt and activation require the same five narrowly scoped Functions", () => {
  const manifest = JSON.parse(
    readFileSync("docs/eden/specs/eva-patient-native-auth-edge-release-20261004.json", "utf8"),
  );
  assert.deepEqual(manifest.domains.patient_native_auth.edgeFunctions, functions);
  const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
  const receiptFunctions = JSON.parse(
    workflow.match(/const names=(\[[^;]+\]);const inventory=/)[1],
  );
  assert.deepEqual(receiptFunctions, functions);
  const source = readFileSync("scripts/patient-native-auth-activation.mjs", "utf8");
  assert.match(source, /"\/opt\/evadisparador\/production\/runtime\.env"/);
});

test("a stale deployed Function version fails before runtime or configuration writes", async () => {
  const env = validEnv();
  const receipt = JSON.parse(env.PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT);
  receipt.functions[0].version = 6;
  env.PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT = JSON.stringify(receipt);
  const mock = managementMock();
  let saved = false;
  await assert.rejects(
    prepareOrEnablePatientNativeAuth(
      env,
      runtimeText().text,
      () => {
        saved = true;
      },
      mock.fetcher,
    ),
    /function_inventory_incomplete/,
  );
  assert.equal(saved, false);
  assert.ok(
    mock.calls.every(
      (call) => call.method === "GET" || call.body?.p_action === "activation_preflight",
    ),
  );
});

function runtimeText({ includeKeys = false, enabled = false } = {}) {
  const lines = [
    `SUPABASE_URL=${projectUrl}`,
    `SUPABASE_SERVICE_ROLE_KEY=${syntheticSecret(32)}`,
    `EVA_PATIENT_AUTH_ENABLED=${enabled ? "true" : "false"}`,
    "UNRELATED_RUNTIME_SETTING=preserve-this-value",
  ];
  const existing = {};
  if (includeKeys) {
    existing.EVA_PATIENT_AUTH_ENCRYPTION_KEY = randomBytes(32).toString("base64");
    existing.EVA_PATIENT_AUTH_PEPPER = syntheticSecret(48);
    existing.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET = `v1,whsec_${randomBytes(32).toString("base64")}`;
    for (const [name, value] of Object.entries(existing)) lines.push(`${name}=${value}`);
  }
  return { text: `${lines.join("\n")}\n`, existing };
}

function managementMock({
  config = {},
  secrets = [],
  preflight = {},
  cutover = { completed: true },
  authConfigReadback = (value) => value,
} = {}) {
  const calls = [];
  let authReads = 0;
  let currentConfig = { sms_autoconfirm: false, ...config };
  let currentSecrets = [...secrets];
  const fetcher = async (url, options) => {
    const parsed = new URL(url);
    const body = options.body === undefined ? undefined : JSON.parse(options.body);
    calls.push({ url, method: options.method ?? "GET", body });
    if (parsed.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_command")) {
      return jsonResponse(
        body.p_action === "activation_preflight"
          ? {
              migrationReady: true,
              dedicatedSenderReady: true,
              nonPatientPhonePasswordCount: 0,
              ...preflight,
            }
          : cutover,
      );
    }
    if (parsed.pathname.endsWith("/functions"))
      return jsonResponse(
        functions.map((slug) => ({ slug, id: `synthetic-${slug}`, version: 7, status: "ACTIVE" })),
      );
    if (parsed.pathname.endsWith("/config/auth")) {
      if (options.method === "PATCH") {
        currentConfig = { ...currentConfig, ...body };
        return new Response(null, { status: 204 });
      }
      return jsonResponse(authConfigReadback({ ...currentConfig }, ++authReads));
    }
    if (parsed.pathname.endsWith("/secrets")) {
      if (options.method === "POST") {
        for (const secret of body) {
          currentSecrets = currentSecrets.filter((item) => item.name !== secret.name);
          currentSecrets.push({ name: secret.name, value: secret.value });
        }
        return new Response(null, { status: 204 });
      }
      return jsonResponse(currentSecrets);
    }
    return jsonResponse({});
  };
  return {
    fetcher,
    calls,
    get config() {
      return currentConfig;
    },
    get secrets() {
      return currentSecrets;
    },
  };
}

function jsonResponse(value) {
  return new Response(JSON.stringify(value), {
    status: 200,
    headers: { "content-type": "application/json" },
  });
}

test("activation spec requires exact mode confirmation, SHA, migration, function set, and smoke proofs", () => {
  const env = validEnv();
  assert.equal(nativeAuthActivationSpec(env).mode, "prepare");
  assert.throws(
    () =>
      nativeAuthActivationSpec({
        ...env,
        PATIENT_NATIVE_AUTH_CONFIRMATION: "ENABLE_PATIENT_NATIVE_AUTH",
      }),
    /confirmation_required/,
  );
  assert.throws(
    () => nativeAuthActivationSpec({ ...env, RELEASE_SHA: "main" }),
    /release_required/,
  );

  const invalidProofs = [
    { releaseSha: "b".repeat(40) },
    { ci: "pending" },
    { migration: "wrong" },
    { nativeProtocolVerified: false },
    { consentedSmokeApproved: false },
    { edgeFunctions: functions.slice(0, -1) },
  ];
  for (const override of invalidProofs) {
    assert.throws(
      () =>
        nativeAuthActivationSpec({
          ...env,
          PATIENT_NATIVE_AUTH_CERTIFICATION: JSON.stringify(validCertification(override)),
        }),
      /certification_invalid/,
    );
  }
});

test("enable mode needs its separate affirmative confirmation", () => {
  const env = validEnv({ PATIENT_NATIVE_AUTH_MODE: "enable" });
  assert.equal(nativeAuthActivationSpec(env).mode, "enable");
  assert.throws(
    () =>
      nativeAuthActivationSpec({
        ...env,
        PATIENT_NATIVE_AUTH_CONFIRMATION: "PREPARE_PATIENT_NATIVE_AUTH",
      }),
    /confirmation_required/,
  );
});

test("runtime parsing rejects duplicate sensitive keys and updates only named values", () => {
  assert.throws(
    () => runtimeValues("EVA_PATIENT_AUTH_ENABLED=false\nEVA_PATIENT_AUTH_ENABLED=true\n"),
    /runtime_duplicate_key/,
  );
  const result = updateRuntime("KEEP=one\nEVA_PATIENT_AUTH_ENABLED=false", {
    EVA_PATIENT_AUTH_ENABLED: "true",
    NEW_KEY: "value",
  });
  assert.deepEqual(runtimeValues(result), {
    KEEP: "one",
    EVA_PATIENT_AUTH_ENABLED: "true",
    NEW_KEY: "value",
  });
});

test("prepare mode stages secrets while keeping feature flag and external phone disabled", async () => {
  const { text } = runtimeText();
  const mock = managementMock();
  const saves = [];
  const result = await prepareOrEnablePatientNativeAuth(
    validEnv(),
    text,
    async (content) => saves.push({ content, externalWrites: mock.calls.length }),
    mock.fetcher,
  );

  assert.equal(result.cutoverRequested, false);
  assert.equal(result.runtimeFlagStaged, false);
  assert.equal(result.runtimeReloadRequired, true);
  assert.equal(result.runtimeActivationProven, false);
  assert.equal(result.realDeliveryProven, false);
  assert.equal(saves.length, 1);
  assert.equal(saves[0].externalWrites, 4); // preflight + function inventory + auth config + secret inventory
  const prepared = runtimeValues(saves[0].content);
  assert.equal(prepared.EVA_PATIENT_AUTH_ENABLED, "false");
  assert.equal(prepared.UNRELATED_RUNTIME_SETTING, "preserve-this-value");
  for (const key of [
    "EVA_PATIENT_AUTH_ENCRYPTION_KEY",
    "EVA_PATIENT_AUTH_PEPPER",
    "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET",
  ])
    assert.ok(prepared[key]);
  assert.notEqual(mock.config.external_phone_enabled, true);
  assert.ok(mock.calls.some(({ url, method }) => url.endsWith("/secrets") && method === "POST"));
  assert.ok(
    mock.calls.some(({ url, method }) => url.endsWith("/config/auth") && method === "PATCH"),
  );
  assert.ok(!mock.calls.some(({ body }) => body?.p_action === "activate_cutover"));
  const exposed = JSON.stringify(result);
  for (const key of [
    "EVA_PATIENT_AUTH_ENCRYPTION_KEY",
    "EVA_PATIENT_AUTH_PEPPER",
    "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET",
  ])
    assert.ok(!exposed.includes(prepared[key]));
});

test("prepare preserves existing key material and confirms exact Auth hooks", async () => {
  const { text, existing } = runtimeText({ includeKeys: true });
  const mock = managementMock({
    secrets: [{ name: "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET", value: "provider-redacted" }],
  });
  const saved = [];
  const result = await prepareOrEnablePatientNativeAuth(
    validEnv(),
    text,
    async (content) => saved.push(content),
    mock.fetcher,
  );
  const parsed = runtimeValues(saved[0]);
  for (const [key, value] of Object.entries(existing)) assert.equal(parsed[key], value);
  assert.equal(result.existingKeysPreserved, true);
  assert.equal(
    mock.config.hook_send_sms_uri,
    "https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/eva-patient-auth-send-sms",
  );
  assert.equal(
    mock.config.hook_before_user_created_uri,
    "pg-functions://postgres/public/eva_patient_auth_before_user_created",
  );
  assert.equal(mock.config.hook_send_sms_enabled, true);
  assert.equal(mock.config.hook_before_user_created_enabled, true);
  assert.equal(mock.config.sms_autoconfirm, false);
});

function authSecretDigest(secret, projectRef = "cuzhggjtfamlhdvbzafj") {
  return createHmac("sha256", projectRef).update(secret).digest("hex");
}

function existingSmsHook(secret) {
  return {
    hook_send_sms_enabled: true,
    hook_send_sms_uri: `${projectUrl}/functions/v1/eva-patient-auth-send-sms`,
    hook_send_sms_secrets: secret,
  };
}

test("prepare replay and enable accept the same raw or project-HMAC key without rotation or exposure", async () => {
  for (const representation of ["raw", "project-hmac"]) {
    const initial = runtimeText({ includeKeys: true });
    let runtime = initial.text;
    const mock = managementMock({
      authConfigReadback: (config) => ({
        ...config,
        ...(representation === "project-hmac" && config.hook_send_sms_secrets
          ? { hook_send_sms_secrets: authSecretDigest(config.hook_send_sms_secrets) }
          : {}),
      }),
    });
    for (const mode of ["prepare", "prepare", "enable"]) {
      const receipt = await prepareOrEnablePatientNativeAuth(
        validEnv({ PATIENT_NATIVE_AUTH_MODE: mode }),
        runtime,
        async (content) => {
          runtime = content;
        },
        mock.fetcher,
      );
      const parsed = runtimeValues(runtime);
      for (const [name, value] of Object.entries(initial.existing)) {
        assert.equal(parsed[name], value, "all preexisting runtime keys must remain unchanged");
        assert.ok(!JSON.stringify(receipt).includes(value));
        assert.ok(!JSON.stringify(receipt).includes(authSecretDigest(value)));
      }
      assert.equal(parsed.UNRELATED_RUNTIME_SETTING, "preserve-this-value");
      assert.equal(receipt.runtimeFlagStaged, mode === "enable");
    }
    const cutovers = mock.calls.filter((call) => call.body?.p_action === "activate_cutover");
    assert.equal(cutovers.length, 1);
  }
});

test("wrong key, project, representation or absent existing-hook secret fails before every write", async () => {
  const { text, existing } = runtimeText({ includeKeys: true });
  const secret = existing.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET;
  const digest = authSecretDigest(secret);
  for (const observed of [
    authSecretDigest(`${secret}different`),
    authSecretDigest(secret, "different-project-ref"),
    authSecretDigest(secret.replace("v1,whsec_", "")),
    createHash("sha256").update(secret).digest("hex"),
    `${secret} `,
    `${digest}\n`,
    digest.toUpperCase(),
    `hash:${digest}`,
    `${secret}|${secret}`,
    "********",
    false,
    {},
    undefined,
    null,
    "",
  ]) {
    for (const mode of ["prepare", "enable"]) {
      const mock = managementMock({ config: existingSmsHook(observed) });
      let saved = false;
      await assert.rejects(
        prepareOrEnablePatientNativeAuth(
          validEnv({ PATIENT_NATIVE_AUTH_MODE: mode }),
          text,
          () => {
            saved = true;
          },
          mock.fetcher,
        ),
        { message: "patient_native_auth_hook_secret_recovery_required" },
      );
      assert.equal(saved, false);
      assert.ok(
        mock.calls.every(
          (call) => call.method === "GET" || call.body?.p_action === "activation_preflight",
        ),
      );
    }
  }
});

test("first preparation without runtime keys accepts only matching HMAC readback of newly staged key", async () => {
  const { text } = runtimeText();
  const mock = managementMock({
    authConfigReadback: (config) => ({
      ...config,
      ...(config.hook_send_sms_secrets
        ? { hook_send_sms_secrets: authSecretDigest(config.hook_send_sms_secrets) }
        : {}),
    }),
  });
  const saves = [];
  const receipt = await prepareOrEnablePatientNativeAuth(
    validEnv(),
    text,
    async (content) => saves.push(content),
    mock.fetcher,
  );
  assert.equal(saves.length, 1);
  const staged = runtimeValues(saves[0]);
  const secret = staged.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET;
  assert.match(secret, /^v1,whsec_[A-Za-z0-9+/]{43}=$/);
  assert.equal(mock.config.hook_send_sms_secrets, secret);
  assert.equal(staged.EVA_PATIENT_AUTH_ENABLED, "false");
  assert.equal(receipt.cutoverRequested, false);
  assert.ok(!JSON.stringify(receipt).includes(secret));
  assert.ok(!JSON.stringify(receipt).includes(authSecretDigest(secret)));
  assert.equal(
    mock.calls.some((call) => call.body?.p_action === "activate_cutover"),
    false,
  );
});

test("an existing disabled hook or active phone config cannot hide an absent Auth binding", async () => {
  for (const config of [
    { hook_send_sms_uri: `${projectUrl}/functions/v1/eva-patient-auth-send-sms` },
    { hook_send_sms_enabled: true },
    { external_phone_enabled: true },
  ]) {
    const mock = managementMock({ config });
    await assert.rejects(
      prepareOrEnablePatientNativeAuth(
        validEnv(),
        runtimeText({ includeKeys: true }).text,
        () => assert.fail("existing hook without binding must not write runtime"),
        mock.fetcher,
      ),
      { message: "patient_native_auth_hook_secret_recovery_required" },
    );
    assert.equal(
      mock.calls.some((call) => call.method === "PATCH"),
      false,
    );
  }
});

test("corrupted or missing hook readback blocks cutover, and final corruption blocks runtime enable", async () => {
  const { text, existing } = runtimeText({ includeKeys: true });
  const secret = existing.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET;
  for (const corruptAt of [2, 3]) {
    for (const corruptValue of [undefined, authSecretDigest("synthetic-other-key")]) {
      const mock = managementMock({
        config: existingSmsHook(secret),
        authConfigReadback: (config, readNumber) => ({
          ...config,
          hook_send_sms_secrets: readNumber === corruptAt ? corruptValue : authSecretDigest(secret),
        }),
      });
      const saves = [];
      await assert.rejects(
        prepareOrEnablePatientNativeAuth(
          validEnv({ PATIENT_NATIVE_AUTH_MODE: "enable" }),
          text,
          async (content) => saves.push(content),
          mock.fetcher,
        ),
        {
          message:
            corruptAt === 2
              ? "patient_native_auth_hook_configuration_unconfirmed"
              : "patient_native_auth_phone_configuration_unconfirmed",
        },
      );
      assert.equal(saves.length, 1);
      assert.equal(runtimeValues(saves[0]).EVA_PATIENT_AUTH_ENABLED, "false");
      for (const [name, value] of Object.entries(existing))
        assert.equal(runtimeValues(saves[0])[name], value);
      assert.equal(
        mock.calls.some((call) => call.body?.p_action === "activate_cutover"),
        corruptAt === 3,
      );
      assert.equal(
        mock.calls.some((call) => call.body?.external_phone_enabled === true),
        corruptAt === 3,
      );
    }
  }
});

test("runtime-file wrapper creates no backup on failed binding and preserves private atomic saves", async () => {
  const directory = mkdtempSync(join(tmpdir(), "eva-native-auth-binding-test-"));
  const runtimePath = join(directory, "runtime.env");
  const { text, existing } = runtimeText({ includeKeys: true });
  const env = validEnv({ PATIENT_NATIVE_AUTH_RUNTIME_ENV: runtimePath });
  const originalFetch = globalThis.fetch;
  writeFileSync(runtimePath, text, { mode: 0o600 });
  try {
    globalThis.fetch = managementMock({ config: existingSmsHook("synthetic-wrong-key") }).fetcher;
    await assert.rejects(activateNativeAuthFromRuntimeFile(env), {
      message: "patient_native_auth_hook_secret_recovery_required",
    });
    assert.deepEqual(readdirSync(directory), ["runtime.env"]);
    assert.equal(readFileSync(runtimePath, "utf8"), text);
    globalThis.fetch = managementMock({
      config: existingSmsHook(authSecretDigest(existing.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET)),
    }).fetcher;
    await activateNativeAuthFromRuntimeFile(env);
    const backupPath = `${runtimePath}.patient-native-auth-${env.RELEASE_SHA}.backup`;
    assert.equal(readFileSync(backupPath, "utf8"), text);
    assert.equal(statSync(backupPath).mode & 0o777, 0o600);
    assert.equal(statSync(runtimePath).mode & 0o777, 0o600);
    assert.equal(readdirSync(directory).length, 2);
  } finally {
    globalThis.fetch = originalFetch;
    rmSync(directory, { recursive: true, force: true });
  }
});

test("final phone readback also preserves both hook URIs and enabled states", async () => {
  for (const override of [
    { hook_send_sms_enabled: false },
    { hook_send_sms_uri: "https://synthetic.example.invalid/changed" },
    { hook_before_user_created_enabled: false },
    { hook_before_user_created_uri: "pg-functions://postgres/public/synthetic_changed" },
  ]) {
    const mock = managementMock({
      authConfigReadback: (config, readNumber) => ({
        ...config,
        ...(readNumber === 3 ? override : {}),
      }),
    });
    const saves = [];
    await assert.rejects(
      prepareOrEnablePatientNativeAuth(
        validEnv({ PATIENT_NATIVE_AUTH_MODE: "enable" }),
        runtimeText({ includeKeys: true }).text,
        async (content) => saves.push(content),
        mock.fetcher,
      ),
      { message: "patient_native_auth_phone_configuration_unconfirmed" },
    );
    assert.equal(saves.length, 1);
    assert.equal(runtimeValues(saves[0]).EVA_PATIENT_AUTH_ENABLED, "false");
  }
});

test("enable mode requests the certified cutover before enabling phone Auth and runtime flag", async () => {
  const { text } = runtimeText();
  const mock = managementMock();
  const saves = [];
  const result = await prepareOrEnablePatientNativeAuth(
    validEnv({ PATIENT_NATIVE_AUTH_MODE: "enable" }),
    text,
    async (content) => saves.push(content),
    mock.fetcher,
  );
  const actions = mock.calls
    .filter(({ url }) => url.includes("eva_patient_auth_command"))
    .map(({ body }) => body.p_action);
  assert.deepEqual(actions, ["activation_preflight", "activate_cutover"]);
  const cutover = mock.calls.find(({ body }) => body?.p_action === "activate_cutover");
  assert.deepEqual(cutover.body.p_payload, {
    actor_user_id: "a1111111-1111-4111-8111-111111111111",
    release_sha: "a".repeat(40),
    authorization_reference: "synthetic-approval-reference",
  });
  assert.equal(mock.config.external_phone_enabled, true);
  assert.equal(mock.config.sms_autoconfirm, false);
  assert.equal(runtimeValues(saves.at(-1)).EVA_PATIENT_AUTH_ENABLED, "true");
  assert.equal(result.cutoverRequested, true);
  assert.equal(result.runtimeFlagStaged, true);
  assert.equal(result.runtimeActivationProven, false);
  assert.equal(result.realDeliveryProven, false);
});

test("missing protocol or consent evidence fails before save or external writes", async () => {
  for (const proof of [
    validCertification({ nativeProtocolVerified: false }),
    validCertification({ consentedSmokeApproved: false }),
  ]) {
    const mock = managementMock();
    let saved = false;
    await assert.rejects(
      prepareOrEnablePatientNativeAuth(
        validEnv({ PATIENT_NATIVE_AUTH_CERTIFICATION: JSON.stringify(proof) }),
        runtimeText().text,
        async () => {
          saved = true;
        },
        mock.fetcher,
      ),
      /certification_invalid/,
    );
    assert.equal(saved, false);
    assert.equal(mock.calls.length, 0);
  }
});

test("database preflight and required active functions fail closed before runtime save", async () => {
  const cases = [
    { preflight: { migrationReady: false } },
    { preflight: { dedicatedSenderReady: false } },
    { preflight: { nonPatientPhonePasswordCount: 1 } },
  ];
  for (const options of cases) {
    const mock = managementMock(options);
    let saved = false;
    await assert.rejects(
      prepareOrEnablePatientNativeAuth(
        validEnv(),
        runtimeText().text,
        async () => {
          saved = true;
        },
        mock.fetcher,
      ),
      /database_preflight_failed/,
    );
    assert.equal(saved, false);
    assert.equal(
      mock.calls.some(({ url, method }) => url.endsWith("/secrets") && method === "POST"),
      false,
    );
  }

  const missingFunctionMock = managementMock();
  const fetchMissingFunction = async (url, options) => {
    if (url.endsWith("/functions"))
      return jsonResponse(
        functions
          .slice(0, -1)
          .map((slug) => ({ slug, id: `synthetic-${slug}`, version: 7, status: "ACTIVE" })),
      );
    return missingFunctionMock.fetcher(url, options);
  };
  await assert.rejects(
    prepareOrEnablePatientNativeAuth(
      validEnv(),
      runtimeText().text,
      async () => {},
      fetchMissingFunction,
    ),
    /function_inventory_incomplete/,
  );
  assert.equal(
    missingFunctionMock.calls.some(
      ({ url, method }) => url.endsWith("/secrets") && method === "POST",
    ),
    false,
  );
});

test("conflicting Auth hooks, unsafe phone config, or unrecoverable hook secret prevent writes", async () => {
  const conflictCases = [
    { config: { hook_send_sms_uri: "https://untrusted.example/hook" } },
    { config: { sms_autoconfirm: true } },
    {
      config: { hook_send_sms_enabled: true },
      secrets: [{ name: "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET", value: "redacted-existing" }],
    },
  ];
  for (const options of conflictCases) {
    const mock = managementMock(options);
    let saved = false;
    await assert.rejects(
      prepareOrEnablePatientNativeAuth(
        validEnv(),
        runtimeText().text,
        async () => {
          saved = true;
        },
        mock.fetcher,
      ),
    );
    assert.equal(saved, false);
    assert.equal(
      mock.calls.some(({ url, method }) => url.endsWith("/secrets") && method === "POST"),
      false,
    );
    assert.equal(
      mock.calls.some(({ url, method }) => url.endsWith("/config/auth") && method === "PATCH"),
      false,
    );
  }
});

test("CLI runtime-file path retains a 0600 backup and atomic 0600 replacement contract", () => {
  const source = readFileSync("scripts/patient-native-auth-activation.mjs", "utf8");
  assert.match(source, /\.patient-native-auth-\$\{spec\.releaseSha\}\.backup/);
  assert.match(source, /writeFileSync\(backup, original, \{ mode: 0o600, flag: "wx" \}\)/);
  assert.match(source, /writeFileSync\(temporary, content, \{ mode: 0o600, flag: "wx" \}\)/);
  assert.match(source, /renameSync\(temporary, runtimePath\)/);
});
