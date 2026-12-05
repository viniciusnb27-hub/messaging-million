import { readFileSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";
import { nativeAuthActivationSpec } from "./patient-native-auth-activation.mjs";

// This self-contained sanitizer also runs inside the remote stdin loader.
// Accept one complete, enumerated code only; never extract a code from log text.
export function nativeAuthRemoteErrorCode(value) {
  const fallback = "patient_native_auth_remote_failed";
  if (typeof value !== "string") return fallback;
  const code = value.replace(/\r?\n$/, "");
  if (/[\r\n\u2028\u2029]/.test(code)) return fallback;
  const allowed = [
    "mode_invalid",
    "confirmation_required",
    "release_required",
    "actor_required",
    "authorization_required",
    "certification_required",
    "certification_invalid",
    "runtime_duplicate_key",
    "management_access_required",
    "runtime_project_invalid",
    "upstream_unavailable",
    "upstream_invalid",
    "database_preflight_failed",
    "deployment_receipt_required",
    "deployment_receipt_invalid",
    "function_inventory_incomplete",
    "phone_autoconfirm_unsafe",
    "existing_hook_conflict",
    "secret_inventory_invalid",
    "hook_secret_recovery_required",
    "existing_phone_configuration_conflict",
    "existing_keys_invalid",
    "hook_configuration_unconfirmed",
    "cutover_denied",
    "phone_configuration_unconfirmed",
    "runtime_path_invalid",
    "remote_input_invalid",
    "remote_receipt_invalid",
    "remote_timeout",
    "remote_failed",
  ];
  return allowed.some((suffix) => code === `patient_native_auth_${suffix}`) ||
    /^patient_native_auth_upstream_http_[1-5][0-9]{2}$/.test(code)
    ? code
    : fallback;
}

export function nativeAuthRemoteFailure(result) {
  if (result.error?.code === "ETIMEDOUT") return "patient_native_auth_remote_timeout";
  if (result.error || result.signal) return "patient_native_auth_remote_failed";
  return nativeAuthRemoteErrorCode(result.stderr);
}

// The protected runner transfers credentials only through encrypted SSH stdin.
// No secret is included in process arguments, temporary files, or output.
export function nativeAuthRemoteRequest(env, source) {
  nativeAuthActivationSpec(env);
  if (
    !env.SUPABASE_ACCESS_TOKEN ||
    !/^[a-zA-Z0-9.-]+$/.test(env.VPS_HOST ?? "") ||
    !/^\d{1,5}$/.test(env.VPS_PORT || "22")
  )
    throw new Error("patient_native_auth_remote_input_invalid");
  const forwarded = Object.fromEntries(
    [
      "SUPABASE_ACCESS_TOKEN",
      "RELEASE_SHA",
      "PATIENT_NATIVE_AUTH_MODE",
      "PATIENT_NATIVE_AUTH_CONFIRMATION",
      "PATIENT_NATIVE_AUTH_ACTOR_ID",
      "PATIENT_NATIVE_AUTH_AUTHORIZATION_REFERENCE",
      "PATIENT_NATIVE_AUTH_CERTIFICATION",
      "PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT",
    ].map((name) => [name, env[name]]),
  );
  const loader =
    `const safeCode=${nativeAuthRemoteErrorCode.toString()};` +
    "let raw='';for await(const part of process.stdin){raw+=part;if(raw.length>262144)process.exit(2)}try{const packet=JSON.parse(raw);const helper=await import('data:text/javascript;base64,'+packet.source);const result=await helper.activateNativeAuthFromRuntimeFile(packet.env);console.log(JSON.stringify(result))}catch(e){console.error(safeCode(e?.message));process.exitCode=1}";
  return {
    args: [
      "-o",
      "BatchMode=yes",
      "-o",
      "HostKeyAlias=eva-production",
      "-o",
      "StrictHostKeyChecking=yes",
      "-o",
      "ConnectTimeout=20",
      "-p",
      env.VPS_PORT || "22",
      `ederson.junior@${env.VPS_HOST}`,
      `node --input-type=module -e '${loader.replaceAll("'", "'\\''")}'`,
    ],
    input: JSON.stringify({ env: forwarded, source: Buffer.from(source).toString("base64") }),
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const source = readFileSync(
      new URL("./patient-native-auth-activation.mjs", import.meta.url),
      "utf8",
    );
    const receiptPath = process.env.PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT_FILE;
    const request = nativeAuthRemoteRequest(
      {
        ...process.env,
        PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT: receiptPath
          ? readFileSync(receiptPath, "utf8")
          : process.env.PATIENT_NATIVE_AUTH_DEPLOYMENT_RECEIPT,
      },
      source,
    );
    const result = spawnSync("ssh", request.args, {
      input: request.input,
      encoding: "utf8",
      timeout: 180_000,
      maxBuffer: 65_536,
    });
    if (result.status !== 0) throw new Error(nativeAuthRemoteFailure(result));
    const receipt = JSON.parse(result.stdout);
    if (receipt.releaseSha !== process.env.RELEASE_SHA || receipt.prepared !== true)
      throw new Error("patient_native_auth_remote_receipt_invalid");
    const fields = [
      "releaseSha",
      "prepared",
      "cutoverRequested",
      "runtimeFlagStaged",
      "runtimeReloadRequired",
      "runtimeActivationProven",
      "realDeliveryProven",
      "existingKeysPreserved",
      "staffEmailConfigurationChanged",
      "passwordPolicyChanged",
      "providerSenderChanged",
    ];
    console.log(JSON.stringify(Object.fromEntries(fields.map((name) => [name, receipt[name]]))));
  } catch (error) {
    // Only bounded codes survive; raw SSH/upstream text may contain credentials.
    console.error(nativeAuthRemoteErrorCode(error?.message));
    process.exitCode = 1;
  }
}
