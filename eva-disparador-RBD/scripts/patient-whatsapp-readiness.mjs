import { pathToFileURL } from "node:url";

const PROJECT = "cuzhggjtfamlhdvbzafj";
const EXPECTED_SMS_URI = `https://${PROJECT}.supabase.co/functions/v1/eva-patient-auth-send-sms`;
const FUNCTION_SLUG = "eva-patient-auth-send-sms";

function booleanOrNull(value) {
  return typeof value === "boolean" ? value : null;
}

function functionActive(inventory) {
  if (!Array.isArray(inventory)) return null;
  if (
    inventory.some(
      (item) =>
        !item ||
        typeof item !== "object" ||
        Array.isArray(item) ||
        typeof item.slug !== "string" ||
        typeof item.status !== "string",
    )
  )
    return null;
  const matches = inventory.filter((item) => item.slug === FUNCTION_SLUG);
  if (matches.length > 1) return null;
  const fn = matches[0];
  return fn ? fn.status === "ACTIVE" : false;
}

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/**
 * Read hosted Auth and Edge Function configuration through GET requests only.
 * The report contains booleans and bounded error codes, never response values.
 * This reports configuration readiness, not delivery or login success.
 */
export async function inspectPatientWhatsappReadiness({
  project = PROJECT,
  accessToken,
  fetcher = fetch,
  runtimeEvidence,
  routeReady,
} = {}) {
  const report = {
    authConfigReadable: false,
    hookSendSmsEnabled: null,
    hookUriMatchesExpected: null,
    signatureSecretConfigured: null,
    signatureSecretMatchProven: false,
    phoneAuthEnabled: null,
    smsAutoconfirmDisabled: null,
    sendSmsFunctionActive: null,
    runtimeReady: booleanOrNull(runtimeEvidence),
    routeReady: booleanOrNull(routeReady),
    configurationReady: false,
    deliveryProven: false,
    errors: [],
  };

  if (project !== PROJECT) {
    report.errors.push("invalid_project");
    return report;
  }

  if (typeof accessToken !== "string" || accessToken.length === 0) {
    report.errors.push("management_access_required");
    return report;
  }

  const base = `https://api.supabase.com/v1/projects/${PROJECT}`;
  async function read(path, errorCode) {
    let response;
    try {
      response = await fetcher(`${base}${path}`, {
        method: "GET",
        headers: { authorization: `Bearer ${accessToken}` },
        redirect: "error",
        signal: AbortSignal.timeout(15_000),
      });
    } catch {
      report.errors.push("upstream_unavailable");
      return undefined;
    }
    if (!response?.ok) {
      report.errors.push(errorCode);
      return undefined;
    }
    try {
      return await response.json();
    } catch {
      report.errors.push("upstream_invalid");
      return undefined;
    }
  }

  const [auth, functions] = await Promise.all([
    read("/config/auth", "auth_config_unavailable"),
    read("/functions", "function_inventory_unavailable"),
  ]);

  if (auth !== undefined && !isRecord(auth)) report.errors.push("auth_config_invalid");
  if (isRecord(auth)) {
    report.authConfigReadable = true;
    report.hookSendSmsEnabled = booleanOrNull(auth.hook_send_sms_enabled);
    report.hookUriMatchesExpected = auth.hook_send_sms_uri === EXPECTED_SMS_URI;
    report.signatureSecretConfigured =
      typeof auth.hook_send_sms_secrets === "string" &&
      auth.hook_send_sms_secrets.trim().length > 0;
    report.phoneAuthEnabled = booleanOrNull(auth.external_phone_enabled);
    report.smsAutoconfirmDisabled = auth.sms_autoconfirm === false;
  }
  if (functions !== undefined && !Array.isArray(functions))
    report.errors.push("function_inventory_invalid");
  report.sendSmsFunctionActive = functionActive(functions);
  if (Array.isArray(functions) && report.sendSmsFunctionActive === null)
    report.errors.push("function_inventory_invalid");

  report.configurationReady =
    report.authConfigReadable &&
    report.hookSendSmsEnabled === true &&
    report.hookUriMatchesExpected === true &&
    report.signatureSecretConfigured === true &&
    report.phoneAuthEnabled === true &&
    report.smsAutoconfirmDisabled === true &&
    report.sendSmsFunctionActive === true &&
    report.errors.length === 0;

  return report;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const report = await inspectPatientWhatsappReadiness({
      accessToken: process.env.SUPABASE_ACCESS_TOKEN,
      runtimeEvidence:
        process.env.PATIENT_WHATSAPP_RUNTIME_READY === "true"
          ? true
          : process.env.PATIENT_WHATSAPP_RUNTIME_READY === "false"
            ? false
            : null,
      routeReady:
        process.env.PATIENT_WHATSAPP_ROUTE_READY === "true"
          ? true
          : process.env.PATIENT_WHATSAPP_ROUTE_READY === "false"
            ? false
            : null,
    });
    console.log(JSON.stringify(report));
    if (report.errors.length > 0) process.exitCode = 1;
  } catch {
    console.error("readiness_probe_failed");
    process.exitCode = 1;
  }
}
