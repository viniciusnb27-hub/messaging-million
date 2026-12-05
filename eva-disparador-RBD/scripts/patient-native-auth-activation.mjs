import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const PROJECT = "cuzhggjtfamlhdvbzafj";
const SMS_URI = `https://${PROJECT}.supabase.co/functions/v1/eva-patient-auth-send-sms`;
const BEFORE_URI = "pg-functions://postgres/public/eva_patient_auth_before_user_created";
const FUNCTIONS = [
  "eva-patient-auth-send-sms",
  "eva-patient-self-registration-complete",
  "eva-clinic-emergency-session",
  "eva-clinic-catalog",
  "eva-clinic-appointment",
];
const KEYS = [
  "EVA_PATIENT_AUTH_ENCRYPTION_KEY",
  "EVA_PATIENT_AUTH_PEPPER",
  "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET",
];
const fail = (code) => {
  throw new Error(`patient_native_auth_${code}`);
};

// Management API v1 returns a project-keyed HMAC for Auth secret fields.
// Compare the complete stored value, including v1,whsec_; never normalize or rotate it.
function authHookSecretMatches(observed, expected) {
  if (typeof observed !== "string") return false;
  if (observed === expected) return true;
  if (observed.length !== 64 || !/^[0-9a-f]{64}$/.test(observed)) return false;
  const digest = createHmac("sha256", PROJECT).update(expected).digest();
  return timingSafeEqual(Buffer.from(observed, "hex"), digest);
}

export function nativeAuthActivationSpec(env) {
  const mode = env.PATIENT_NATIVE_AUTH_MODE ?? "prepare";
  if (!["prepare", "enable"].includes(mode)) fail("mode_invalid");
  if (
    env.PATIENT_NATIVE_AUTH_CONFIRMATION !==
    (mode === "prepare" ? "PREPARE_PATIENT_NATIVE_AUTH" : "ENABLE_PATIENT_NATIVE_AUTH")
  )
    fail("confirmation_required");
  if (!/^[0-9a-f]{40}$/.test(env.RELEASE_SHA ?? "")) fail("release_required");
  if (!/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(env.PATIENT_NATIVE_AUTH_ACTOR_ID ?? ""))
    fail("actor_required");
  if (
    (env.PATIENT_NATIVE_AUTH_AUTHORIZATION_REFERENCE ?? "").length < 8 ||
    env.PATIENT_NATIVE_AUTH_AUTHORIZATION_REFERENCE.length > 300
  )
    fail("authorization_required");
  let proof;
  try {
    proof = JSON.parse(env.PATIENT_NATIVE_AUTH_CERTIFICATION ?? "");
  } catch {
    fail("certification_required");
  }
  if (
    proof?.releaseSha !== env.RELEASE_SHA ||
    proof.ci !== "success" ||
    proof.migration !== "20261004045830" ||
    proof.nativeProtocolVerified !== true ||
    proof.consentedSmokeApproved !== true ||
    !Array.isArray(proof.edgeFunctions) ||
    proof.edgeFunctions.length !== FUNCTIONS.length ||
    FUNCTIONS.some((name) => !proof.edgeFunctions.includes(name))
  )
    fail("certification_invalid");
  return {
    mode,
    releaseSha: env.RELEASE_SHA,
    actorId: env.PATIENT_NATIVE_AUTH_ACTOR_ID,
    authorizationReference: env.PATIENT_NATIVE_AUTH_AUTHORIZATION_REFERENCE,
  };
}

export function runtimeValues(text) {
  const result = {};
  for (const line of text.split(/\r?\n/)) {
    const match = /^([A-Z][A-Z0-9_]*)=(.*)$/.exec(line);
    if (!match) continue;
    if (
      [...KEYS, "EVA_PATIENT_AUTH_ENABLED", "SUPABASE_SERVICE_ROLE_KEY"].includes(match[1]) &&
      match[1] in result
    )
      fail("runtime_duplicate_key");
    result[match[1]] = match[2];
  }
  return result;
}
export function updateRuntime(text, updates) {
  const remaining = new Map(Object.entries(updates));
  const lines = text.split(/\r?\n/).map((line) => {
    const key = /^([A-Z][A-Z0-9_]*)=/.exec(line)?.[1];
    if (!key || !remaining.has(key)) return line;
    const value = remaining.get(key);
    remaining.delete(key);
    return `${key}=${value}`;
  });
  for (const [key, value] of remaining) lines.push(`${key}=${value}`);
  return lines.join("\n").replace(/\n*$/, "\n");
}

/** Called only by an explicitly authorized operator after immutable release
 * certification. Runtime reload is a separate app-only runtime_recreate deployment:
 * Docker restart does not reload --env-file. No OTP or provider call is made. */
export async function prepareOrEnablePatientNativeAuth(
  env,
  runtimeText,
  saveRuntime,
  fetcher = fetch,
) {
  const spec = nativeAuthActivationSpec(env);
  if (!env.SUPABASE_ACCESS_TOKEN) fail("management_access_required");
  const values = runtimeValues(runtimeText);
  if (values.SUPABASE_URL !== `https://${PROJECT}.supabase.co` || !values.SUPABASE_SERVICE_ROLE_KEY)
    fail("runtime_project_invalid");
  const headers = {
    authorization: `Bearer ${env.SUPABASE_ACCESS_TOKEN}`,
    "content-type": "application/json",
  };
  const rpcHeaders = {
    apikey: values.SUPABASE_SERVICE_ROLE_KEY,
    authorization: `Bearer ${values.SUPABASE_SERVICE_ROLE_KEY}`,
    "content-type": "application/json",
  };
  const base = `https://api.supabase.com/v1/projects/${PROJECT}`;
  async function request(url, method = "GET", body, requestHeaders = headers, empty = false) {
    let response;
    try {
      response = await fetcher(url, {
        method,
        headers: requestHeaders,
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
        signal: AbortSignal.timeout(30_000),
      });
    } catch {
      fail("upstream_unavailable");
    }
    if (!response.ok) fail(`upstream_http_${response.status}`);
    if (empty) return null;
    try {
      return await response.json();
    } catch {
      fail("upstream_invalid");
    }
  }
  const command = (action, payload = {}) =>
    request(
      `https://${PROJECT}.supabase.co/rest/v1/rpc/eva_patient_auth_command`,
      "POST",
      { p_action: action, p_payload: payload },
      rpcHeaders,
    );
  const preflight = await command("activation_preflight");
  if (
    preflight?.migrationReady !== true ||
    preflight.dedicatedSenderReady !== true ||
    preflight.nonPatientPhonePasswordCount !== 0
  )
    fail("database_preflight_failed");
  const deployed = await request(`${base}/functions`);
  let deploymentReceipt;
  try {
    deploymentReceipt = JSON.parse(env.PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT ?? "");
  } catch {
    fail("deployment_receipt_required");
  }
  if (
    deploymentReceipt?.releaseSha !== spec.releaseSha ||
    deploymentReceipt.scope !== "patient_native_auth" ||
    !Array.isArray(deploymentReceipt.functions) ||
    deploymentReceipt.functions.length !== FUNCTIONS.length ||
    FUNCTIONS.some(
      (name) =>
        !deploymentReceipt.functions.some(
          (item) =>
            item.slug === name &&
            Number.isInteger(item.version) &&
            item.version > 0 &&
            typeof item.id === "string",
        ),
    )
  )
    fail("deployment_receipt_invalid");
  if (
    !Array.isArray(deployed) ||
    FUNCTIONS.some(
      (name) =>
        !deployed.some(
          (item) =>
            item.slug === name &&
            item.status === "ACTIVE" &&
            deploymentReceipt.functions.some(
              (receipt) =>
                receipt.slug === name && receipt.id === item.id && receipt.version === item.version,
            ),
        ),
    )
  )
    fail("function_inventory_incomplete");
  const config = await request(`${base}/config/auth`);
  if (!config || config.sms_autoconfirm !== false) fail("phone_autoconfirm_unsafe");
  for (const [field, expected] of [
    ["hook_send_sms_uri", SMS_URI],
    ["hook_before_user_created_uri", BEFORE_URI],
  ]) {
    if (config[field] && config[field] !== expected) fail("existing_hook_conflict");
  }
  const secrets = await request(`${base}/secrets`);
  if (!Array.isArray(secrets)) fail("secret_inventory_invalid");
  if (
    secrets.some((item) => item.name === "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET") &&
    !values.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET
  )
    fail("hook_secret_recovery_required");
  if (
    (config.hook_send_sms_enabled === true || config.external_phone_enabled === true) &&
    !values.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET
  )
    fail("existing_phone_configuration_conflict");
  const prepared = {
    EVA_PATIENT_AUTH_ENCRYPTION_KEY:
      values.EVA_PATIENT_AUTH_ENCRYPTION_KEY || randomBytes(32).toString("base64"),
    EVA_PATIENT_AUTH_PEPPER:
      values.EVA_PATIENT_AUTH_PEPPER || randomBytes(48).toString("base64url"),
    EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET:
      values.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET ||
      `v1,whsec_${randomBytes(32).toString("base64")}`,
    EVA_PATIENT_AUTH_ENABLED: values.EVA_PATIENT_AUTH_ENABLED === "true" ? "true" : "false",
  };
  if (
    !/^[A-Za-z0-9+/]{43}=$/.test(prepared.EVA_PATIENT_AUTH_ENCRYPTION_KEY) ||
    prepared.EVA_PATIENT_AUTH_PEPPER.length < 32 ||
    !/^v1,whsec_[A-Za-z0-9+/]{43}=$/.test(prepared.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET)
  )
    fail("existing_keys_invalid");
  const existingSmsHook =
    Boolean(config.hook_send_sms_uri) ||
    config.hook_send_sms_enabled === true ||
    config.external_phone_enabled === true;
  const absentHookSecret =
    config.hook_send_sms_secrets === undefined ||
    config.hook_send_sms_secrets === null ||
    config.hook_send_sms_secrets === "";
  if (
    (existingSmsHook || !absentHookSecret) &&
    !authHookSecretMatches(
      config.hook_send_sms_secrets,
      prepared.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET,
    )
  )
    fail("hook_secret_recovery_required");
  // Persist generated key material before external writes, so an interrupted
  // preparation is recoverable without rotating ciphertext or hook secrets.
  const preparedText = updateRuntime(runtimeText, prepared);
  await saveRuntime(preparedText);
  await request(
    `${base}/secrets`,
    "POST",
    [
      {
        name: "EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET",
        value: prepared.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET,
      },
      { name: "EVA_PATIENT_AUTH_ENABLED", value: prepared.EVA_PATIENT_AUTH_ENABLED },
    ],
    headers,
    true,
  );
  await request(
    `${base}/config/auth`,
    "PATCH",
    {
      hook_before_user_created_enabled: true,
      hook_before_user_created_uri: BEFORE_URI,
      hook_send_sms_enabled: true,
      hook_send_sms_uri: SMS_URI,
      hook_send_sms_secrets: prepared.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET,
    },
    headers,
    true,
  );
  const installed = await request(`${base}/config/auth`);
  if (
    installed.hook_before_user_created_enabled !== true ||
    installed.hook_before_user_created_uri !== BEFORE_URI ||
    installed.hook_send_sms_enabled !== true ||
    installed.hook_send_sms_uri !== SMS_URI ||
    !authHookSecretMatches(
      installed.hook_send_sms_secrets,
      prepared.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET,
    )
  )
    fail("hook_configuration_unconfirmed");
  if (spec.mode === "enable") {
    const activated = await command("activate_cutover", {
      actor_user_id: spec.actorId,
      release_sha: spec.releaseSha,
      authorization_reference: spec.authorizationReference,
    });
    if (activated?.completed !== true) fail("cutover_denied");
    await request(
      `${base}/secrets`,
      "POST",
      [{ name: "EVA_PATIENT_AUTH_ENABLED", value: "true" }],
      headers,
      true,
    );
    await request(`${base}/config/auth`, "PATCH", { external_phone_enabled: true }, headers, true);
    const after = await request(`${base}/config/auth`);
    if (
      after.external_phone_enabled !== true ||
      after.sms_autoconfirm !== false ||
      after.hook_before_user_created_enabled !== true ||
      after.hook_before_user_created_uri !== BEFORE_URI ||
      after.hook_send_sms_enabled !== true ||
      after.hook_send_sms_uri !== SMS_URI ||
      !authHookSecretMatches(
        after.hook_send_sms_secrets,
        prepared.EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET,
      )
    )
      fail("phone_configuration_unconfirmed");
    await saveRuntime(updateRuntime(preparedText, { EVA_PATIENT_AUTH_ENABLED: "true" }));
  }
  return {
    releaseSha: spec.releaseSha,
    prepared: true,
    cutoverRequested: spec.mode === "enable",
    runtimeFlagStaged: spec.mode === "enable",
    runtimeReloadRequired: true,
    runtimeActivationProven: false,
    realDeliveryProven: false,
    existingKeysPreserved: true,
    staffEmailConfigurationChanged: false,
    passwordPolicyChanged: false,
    providerSenderChanged: false,
  };
}

export async function activateNativeAuthFromRuntimeFile(env) {
  const runtimePath =
    env.PATIENT_NATIVE_AUTH_RUNTIME_ENV ?? "/opt/evadisparador/production/runtime.env";
  if (
    !path.isAbsolute(runtimePath) ||
    path.basename(runtimePath) !== "runtime.env" ||
    !fs.lstatSync(runtimePath).isFile() ||
    fs.lstatSync(runtimePath).isSymbolicLink()
  )
    fail("runtime_path_invalid");
  const original = fs.readFileSync(runtimePath, "utf8");
  const spec = nativeAuthActivationSpec(env);
  const backup = `${runtimePath}.patient-native-auth-${spec.releaseSha}.backup`;
  const save = (content) => {
    // Do not materialize a backup until all preflight and existing-key binding checks pass.
    if (!fs.existsSync(backup)) fs.writeFileSync(backup, original, { mode: 0o600, flag: "wx" });
    const temporary = `${runtimePath}.patient-native-auth-${randomBytes(8).toString("hex")}.tmp`;
    fs.writeFileSync(temporary, content, { mode: 0o600, flag: "wx" });
    fs.renameSync(temporary, runtimePath);
  };
  return prepareOrEnablePatientNativeAuth(env, original, save);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    console.log(JSON.stringify(await activateNativeAuthFromRuntimeFile(process.env)));
  } catch (error) {
    console.error(
      /^patient_native_auth_[a-z0-9_]+$/.test(error?.message ?? "")
        ? error.message
        : "patient_native_auth_activation_failed",
    );
    process.exitCode = 1;
  }
}
