import { randomBytes } from "node:crypto";
import { pathToFileURL } from "node:url";

const PROJECT = "cuzhggjtfamlhdvbzafj";
const FLAGS = [
  "EVA_PATIENT_SELF_REGISTRATION_ENABLED",
  "EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED",
];
const KEYS = [
  "EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET",
  "EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET",
];

export function activationSpec(env) {
  if (env.PATIENT_REGISTRATION_CONFIRMATION !== "ENABLE_PATIENT_SELF_REGISTRATION_OTP")
    throw new Error("patient_registration_confirmation_required");
  if (!/^[a-f0-9]{40}$/.test(env.RELEASE_SHA ?? ""))
    throw new Error("patient_registration_release_required");
  let spec;
  try {
    spec = JSON.parse(env.PATIENT_REGISTRATION_SPEC ?? "");
  } catch {
    throw new Error("patient_registration_spec_invalid");
  }
  const names = [
    "empresaId",
    "productId",
    "deviceId",
    "actorUserId",
    "authorizationReference",
    "reason",
  ];
  if (!spec || Array.isArray(spec) || Object.keys(spec).some((name) => !names.includes(name)))
    throw new Error("patient_registration_spec_invalid");
  for (const name of names.slice(0, 4)) {
    if (!/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(spec[name] ?? ""))
      throw new Error("patient_registration_identifier_invalid");
  }
  for (const name of names.slice(4)) {
    if (typeof spec[name] !== "string" || spec[name].trim().length < 8 || spec[name].length > 300)
      throw new Error("patient_registration_authority_required");
  }
  return spec;
}

export async function activatePatientRegistration(env, fetcher = fetch, mask = () => {}) {
  const spec = activationSpec(env);
  if (!env.SUPABASE_ACCESS_TOKEN)
    throw new Error("patient_registration_management_access_required");
  const managementHeaders = {
    Authorization: `Bearer ${env.SUPABASE_ACCESS_TOKEN}`,
    "Content-Type": "application/json",
  };
  async function request(url, headers, method = "GET", body, expectJson = true) {
    let response;
    try {
      response = await fetcher(url, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        signal: AbortSignal.timeout(30_000),
      });
    } catch {
      // Never print exception URLs, credential headers or provider responses.
      throw new Error("patient_registration_api_unavailable");
    }
    if (!response.ok) throw new Error(`patient_registration_api_http_${response.status}`);
    // Secret writes may acknowledge success with an empty body. Their state is
    // verified by the following inventory read, never by a response payload.
    if (!expectJson) return undefined;
    try {
      return await response.json();
    } catch {
      throw new Error("patient_registration_api_response_invalid");
    }
  }
  const base = `https://api.supabase.com/v1/projects/${PROJECT}`;
  const inventory = await request(`${base}/secrets`, managementHeaders);
  if (!Array.isArray(inventory)) throw new Error("patient_registration_secret_inventory_invalid");
  const existing = new Set(inventory.map((entry) => entry.name));
  // Do not rotate existing challenge/HMAC keys: persisted challenges depend on them.
  // The management API may return digests rather than plaintext values.
  const missingKeys = KEYS.filter((name) => !existing.has(name)).map((name) => {
    const value = randomBytes(48).toString("hex");
    mask(value);
    return { name, value };
  });
  const apiKeys = await request(`${base}/api-keys?reveal=true`, managementHeaders);
  const serviceKey = apiKeys.find((entry) => entry.name === "service_role")?.api_key;
  if (typeof serviceKey !== "string" || serviceKey.length < 32)
    throw new Error("patient_registration_service_access_required");
  mask(serviceKey);
  const rpcHeaders = {
    apikey: serviceKey,
    Authorization: `Bearer ${serviceKey}`,
    "Content-Type": "application/json",
  };
  const payload = {
    deviceId: spec.deviceId,
    authorizationReference: spec.authorizationReference.trim(),
    reason: spec.reason.trim(),
  };
  const query = new URLSearchParams({
    empresa_id: `eq.${spec.empresaId}`,
    product_id: `eq.${spec.productId}`,
    actor_user_id: `eq.${spec.actorUserId}`,
    command_type: "eq.patient.self_registration_sender.configure",
    status: "eq.EXECUTED",
    external_effect: "eq.false",
    select: "idempotency_key,payload,result",
    limit: "2",
  });
  const commands = await request(
    `https://${PROJECT}.supabase.co/rest/v1/eva_commands?${query}`,
    rpcHeaders,
  );
  if (!Array.isArray(commands) || commands.length > 1)
    throw new Error("patient_registration_configuration_ambiguous");
  let commandKey = `patient-registration-sender:${env.RELEASE_SHA}`;
  if (commands.length === 1) {
    const saved = commands[0];
    if (
      !/^patient-registration-sender:[a-f0-9]{40}$/.test(saved?.idempotency_key ?? "") ||
      !saved?.payload ||
      Object.keys(saved.payload).length !== 3 ||
      Object.entries(payload).some(([name, value]) => saved.payload[name] !== value) ||
      saved.result?.outcome !== "READY" ||
      saved.result?.externalEffects !== false ||
      saved.result?.empresaId !== spec.empresaId ||
      saved.result?.productId !== spec.productId ||
      saved.result?.deviceId !== spec.deviceId ||
      saved.result?.provider !== "uazapi" ||
      !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(saved.result?.agentId ?? "")
    )
      throw new Error("patient_registration_configuration_conflict");
    // Recover a previously executed, exactly matching configuration command.
    // Its original immutable key is durable across forward-only app releases.
    // The service-only RPC rechecks the actor and current route on every replay.
    // This never deploys the old SHA or changes the approved sender payload.
    commandKey = saved.idempotency_key;
  }
  const result = await request(
    `https://${PROJECT}.supabase.co/rest/v1/rpc/eva_patient_self_registration_sender_configure`,
    rpcHeaders,
    "POST",
    {
      p_empresa_id: spec.empresaId,
      p_product_id: spec.productId,
      p_device_id: spec.deviceId,
      p_actor_user_id: spec.actorUserId,
      p_authorization_reference: spec.authorizationReference,
      p_reason: spec.reason,
      p_idempotency_key: commandKey,
    },
  );
  if (result?.outcome !== "READY" || result?.externalEffects !== false)
    throw new Error("patient_registration_sender_not_ready");
  const prepareOnly = env.PATIENT_REGISTRATION_PREPARE_ONLY === "true";
  // Only the two self-registration flags; never legacy OTP, campaigns or replies.
  const changes = [
    ...missingKeys,
    ...(prepareOnly ? [] : FLAGS.map((name) => ({ name, value: "true" }))),
  ];
  if (changes.length) await request(`${base}/secrets`, managementHeaders, "POST", changes, false);
  const after = await request(`${base}/secrets`, managementHeaders);
  if (
    ![...KEYS, ...(prepareOnly ? [] : FLAGS)].every((name) =>
      after.some((entry) => entry.name === name),
    )
  )
    throw new Error("patient_registration_secret_presence_unconfirmed");
  return {
    senderConfigured: true,
    configurationReplayed: commands.length === 1,
    missingKeysCreated: missingKeys.length,
    existingKeysPreserved: true,
    selfRegistrationDeliveryEnabled: !prepareOnly,
    campaignsAndRepliesChanged: false,
    clinicalConfigChanged: false,
    realDeliveryProven: false,
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const result = await activatePatientRegistration(process.env, fetch, (secret) => {
      if (process.env.GITHUB_ACTIONS === "true") process.stdout.write(`::add-mask::${secret}\n`);
    });
    console.log(JSON.stringify(result));
  } catch (error) {
    const message = error instanceof Error ? error.message : "";
    console.error(
      /^patient_registration_[a-z0-9_]+$/.test(message)
        ? message
        : "patient_registration_activation_failed",
    );
    process.exitCode = 1;
  }
}
