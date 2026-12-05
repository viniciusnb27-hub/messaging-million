import fs from "node:fs";
import path from "node:path";
import { randomBytes } from "node:crypto";
import { spawnSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const PROJECT = "cuzhggjtfamlhdvbzafj";
const PROJECT_URL = `https://${PROJECT}.supabase.co`;
const FIELDS = ["EVA_PATIENT_AUTH_PUBLISHABLE_KEY", "EVA_PATIENT_AUTH_SERVICE_KEY"];
const PRESERVED_FIELDS = [
  "SUPABASE_PUBLISHABLE_KEY",
  "VITE_SUPABASE_PUBLISHABLE_KEY",
  "SUPABASE_SERVICE_ROLE_KEY",
];
const fail = (suffix) => {
  throw new Error(`patient_runtime_binding_${suffix}`);
};

export function bindingSpec(env) {
  if (env.PATIENT_RUNTIME_BINDING_CONFIRMATION !== "BIND_EXISTING_PATIENT_RUNTIME_KEYS")
    fail("confirmation_required");
  if (!/^[a-f0-9]{40}$/.test(env.RELEASE_SHA ?? "")) fail("release_required");
  if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(env.BINDING_ACTOR_ID ?? ""))
    fail("actor_required");
  for (const name of ["BINDING_AUTHORIZATION_REFERENCE", "BINDING_REASON"])
    if (typeof env[name] !== "string" || env[name].trim().length < 8 || env[name].length > 300)
      fail("authorization_required");
  if (!/^[0-9]+-[0-9]+$/.test(env.BINDING_RUN_ID ?? "")) fail("run_required");
  return {
    releaseSha: env.RELEASE_SHA,
    actorUserId: env.BINDING_ACTOR_ID,
    authorizationReference: env.BINDING_AUTHORIZATION_REFERENCE.trim(),
    reason: env.BINDING_REASON.trim(),
    runId: env.BINDING_RUN_ID,
  };
}

export function bindingValues(text) {
  const values = {};
  for (const line of text.split(/\r?\n/)) {
    const match = /^([A-Z][A-Z0-9_]*)=(.*)$/.exec(line);
    if (!match) continue;
    if ([...FIELDS, ...PRESERVED_FIELDS, "SUPABASE_URL"].includes(match[1]) && match[1] in values)
      fail("runtime_duplicate_key");
    values[match[1]] = match[2];
  }
  if (values.SUPABASE_URL !== PROJECT_URL) fail("runtime_project_invalid");
  if (
    !PRESERVED_FIELDS.every((name) => typeof values[name] === "string" && values[name].length > 0)
  )
    fail("runtime_key_missing");
  return values;
}

export function bindingRuntime(text, keys) {
  const existing = bindingValues(text);
  if (
    !keys ||
    Object.keys(keys).sort().join(",") !== "publicKey,serviceKey" ||
    ![keys.publicKey, keys.serviceKey].every(
      (value) => typeof value === "string" && /^[A-Za-z0-9_.-]{32,4096}$/.test(value),
    ) ||
    keys.publicKey === keys.serviceKey
  )
    fail("keys_invalid");
  const replacements = {
    EVA_PATIENT_AUTH_PUBLISHABLE_KEY: keys.publicKey,
    EVA_PATIENT_AUTH_SERVICE_KEY: keys.serviceKey,
  };
  // Keep delimiters and every unrelated byte, including flags and URLs.
  const updated = text.replace(/^([A-Z][A-Z0-9_]*)=([^\r\n]*)/gm, (line, name) =>
    FIELDS.includes(name) ? `${name}=${replacements[name]}` : line,
  );
  const missing = FIELDS.filter((name) => !(name in existing));
  if (!missing.length) return updated;
  const delimiter = text.includes("\r\n") ? "\r\n" : "\n";
  return (
    updated +
    (updated.endsWith("\n") ? "" : delimiter) +
    missing.map((name) => `${name}=${replacements[name]}${delimiter}`).join("")
  );
}

async function request(fetcher, url, options = {}) {
  try {
    return await fetcher(url, { ...options, signal: AbortSignal.timeout(15_000) });
  } catch {
    fail("upstream_unavailable");
  }
}

export async function proveBinding(keys, fetcher = fetch) {
  const auth = await request(fetcher, `${PROJECT_URL}/auth/v1/settings`, {
    headers: { apikey: keys.publicKey },
  });
  await auth.body?.cancel();
  if (auth.status !== 200) fail("public_credential_rejected");
  const authNegative = await request(fetcher, `${PROJECT_URL}/auth/v1/settings`, {
    headers: { apikey: "diagnostic-invalid-public-key-not-a-key" },
  });
  await authNegative.body?.cancel();
  if (authNegative.status !== 401) fail("public_negative_probe_failed");
  // REST OpenAPI root is secret-only; never use it to reject a public key.
  const rest = await request(fetcher, `${PROJECT_URL}/rest/v1/`, {
    headers: { apikey: keys.serviceKey },
  });
  await rest.body?.cancel();
  if (rest.status !== 200) fail("rest_credential_rejected");
  const probe = async (key) => {
    const response = await request(
      fetcher,
      `${PROJECT_URL}/functions/v1/eva-patient-first-access-otp-worker`,
      {
        method: "POST",
        headers: {
          apikey: key,
          "content-type": "application/json",
        },
        // Never use {}: that is the real batch path. This fails before SQL/sends.
        body: JSON.stringify({ purpose: "DIAGNOSTIC_INVALID" }),
      },
    );
    const body = await response.json().catch(() => null);
    return { status: response.status, denied: body?.ok === false };
  };
  const valid = await probe(keys.serviceKey);
  if (valid.status !== 400 || !valid.denied) fail("edge_credential_rejected");
  const invalid = await probe("diagnostic-invalid-service-credential-not-a-key");
  if (invalid.status !== 401) fail("edge_negative_probe_failed");
  return {
    publicAuthCredentialVerified: true,
    publicNegativeProbeVerified: true,
    restCredentialsVerified: true,
    edgeCredentialVerified: true,
    negativeProbeVerified: true,
  };
}

export function selectExistingKeys(inventory) {
  if (
    !Array.isArray(inventory) ||
    inventory.some((entry) => !entry || typeof entry !== "object" || Array.isArray(entry))
  )
    fail("inventory_invalid");
  const active = inventory.filter((entry) => entry.disabled !== true);
  const anon = active.filter((entry) => entry.type === "publishable" && entry.name === "default");
  const service = active.filter((entry) => entry.type === "secret" && entry.name === "default");
  if (anon.length !== 1 || service.length !== 1) fail("inventory_ambiguous");
  // Reuse only the existing named modern pair; do not create or rotate keys.
  const keys = { publicKey: anon[0].api_key, serviceKey: service[0].api_key };
  if (
    typeof keys.publicKey !== "string" ||
    typeof keys.serviceKey !== "string" ||
    !keys.publicKey.startsWith("sb_publishable_") ||
    !keys.serviceKey.startsWith("sb_secret_")
  )
    fail("inventory_invalid");
  bindingRuntime(
    `SUPABASE_URL=${PROJECT_URL}\n${PRESERVED_FIELDS.map((name) => `${name}=existing-value`).join("\n")}\n`,
    keys,
  );
  return keys;
}

function protectedFile(file, mode, filesystem = fs) {
  const stat = filesystem.lstatSync(file);
  if (
    stat.isSymbolicLink() ||
    !stat.isFile() ||
    stat.nlink !== 1 ||
    stat.uid !== process.getuid() ||
    (stat.mode & 0o777) !== mode
  )
    fail("runtime_owner_or_mode_invalid");
}

export async function bindRuntimeOnHost(packet, fetcher = fetch, filesystem = fs) {
  const spec = bindingSpec(packet.env);
  const directory = "/opt/evadisparador/production";
  for (const parentPath of [directory, `${directory}/releases`, `${directory}/releases/history`]) {
    if (filesystem.realpathSync(parentPath) !== parentPath) fail("runtime_path_invalid");
    const parent = filesystem.lstatSync(parentPath);
    if (!parent.isDirectory() || parent.uid !== process.getuid() || (parent.mode & 0o022) !== 0)
      fail("runtime_owner_or_mode_invalid");
  }
  const file = path.join(directory, "runtime.env");
  protectedFile(file, 0o600, filesystem);
  const original = filesystem.readFileSync(file, "utf8");
  const updated = bindingRuntime(original, packet.keys);
  const proof = await proveBinding(packet.keys, fetcher);
  protectedFile(file, 0o600, filesystem);
  if (filesystem.readFileSync(file, "utf8") !== original) fail("runtime_changed_concurrently");
  const receipt = {
    ...spec,
    ...proof,
    staged: true,
    changed: updated !== original,
    runtimeReloadRequired: true,
    realDeliveryProven: false,
    schedulerConfigurationChanged: false,
    remoteSecretsChanged: false,
    providerConfigurationChanged: false,
  };
  if (updated !== original) {
    // Exclusive recoverable copy; never print or upload it. No rollback action.
    filesystem.writeFileSync(
      `${file}.patient-binding-${spec.releaseSha}-${spec.runId}.backup`,
      original,
      {
        mode: 0o600,
        flag: "wx",
      },
    );
    const temporary = `${file}.patient-binding-${randomBytes(12).toString("hex")}.tmp`;
    filesystem.writeFileSync(temporary, updated, { mode: 0o600, flag: "wx" });
    filesystem.renameSync(temporary, file);
    protectedFile(file, 0o600, filesystem);
    if (filesystem.readFileSync(file, "utf8") !== updated) fail("runtime_write_unconfirmed");
  }
  filesystem.writeFileSync(
    `${directory}/releases/history/patient-binding-${spec.releaseSha}-${spec.runId}.json`,
    JSON.stringify(receipt) + "\n",
    { mode: 0o600, flag: "wx" },
  );
  return receipt;
}

export function safeBindingError(value) {
  return /^patient_runtime_binding_(confirmation_required|release_required|actor_required|actor_lookup_failed|authorization_required|run_required|runtime_duplicate_key|runtime_project_invalid|runtime_key_missing|keys_invalid|upstream_unavailable|public_credential_rejected|public_negative_probe_failed|rest_credential_rejected|edge_credential_rejected|edge_negative_probe_failed|inventory_invalid|inventory_ambiguous|runtime_owner_or_mode_invalid|runtime_path_invalid|runtime_changed_concurrently|runtime_write_unconfirmed|management_access_required|management_read_failed|remote_input_invalid|remote_failed|receipt_invalid)$/.test(
    value ?? "",
  )
    ? value
    : "patient_runtime_binding_remote_failed";
}

export async function runBinding(env, fetcher = fetch, execute = spawnSync) {
  const spec = bindingSpec(env);
  if (!env.SUPABASE_ACCESS_TOKEN) fail("management_access_required");
  if (!/^[a-zA-Z0-9.-]+$/.test(env.VPS_HOST ?? "") || !/^\d{1,5}$/.test(env.VPS_PORT || "22"))
    fail("remote_input_invalid");
  const managementHeaders = {
    authorization: `Bearer ${env.SUPABASE_ACCESS_TOKEN}`,
    "content-type": "application/json",
  };
  // Fixed SELECT through the privileged Management channel: the restricted
  // read_only role cannot execute the canonical private authority helpers.
  // No arbitrary SQL, DML, DDL or grant. UUID is validated before this request.
  const actorResponse = await request(
    fetcher,
    `https://api.supabase.com/v1/projects/${PROJECT}/database/query`,
    {
      method: "POST",
      headers: managementHeaders,
      body: JSON.stringify({
        query: `select coalesce(private.eva_is_c_level_owner('${spec.actorUserId}'::uuid),false) and coalesce(private.eva_profile_is_active('${spec.actorUserId}'::uuid),false) and exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null and actor_user_id='${spec.actorUserId}'::uuid) as authorized`,
        read_only: false,
      }),
    },
  );
  if (!actorResponse.ok) fail("actor_lookup_failed");
  const actor = await actorResponse.json().catch(() => null);
  if (!Array.isArray(actor) || actor.length !== 1 || actor[0]?.authorized !== true)
    fail("actor_required");
  const response = await request(
    fetcher,
    `https://api.supabase.com/v1/projects/${PROJECT}/api-keys?reveal=true`,
    { headers: managementHeaders },
  );
  if (!response.ok) fail("management_read_failed");
  const keys = selectExistingKeys(await response.json().catch(() => null));
  await proveBinding(keys, fetcher);
  const forwarded = Object.fromEntries(
    [
      "RELEASE_SHA",
      "PATIENT_RUNTIME_BINDING_CONFIRMATION",
      "BINDING_ACTOR_ID",
      "BINDING_AUTHORIZATION_REFERENCE",
      "BINDING_REASON",
      "BINDING_RUN_ID",
    ].map((name) => [name, env[name]]),
  );
  const source = fs.readFileSync(new URL(import.meta.url), "utf8");
  const loader =
    "let raw='';for await(const part of process.stdin){raw+=part;if(raw.length>262144)process.exit(2)}try{const p=JSON.parse(raw);const h=await import('data:text/javascript;base64,'+p.source);console.log(JSON.stringify(await h.bindRuntimeOnHost(p)))}catch{console.error('patient_runtime_binding_remote_failed');process.exitCode=1}";
  const args = [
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
    `flock -n /opt/evadisparador/production/releases/deploy.lock node --input-type=module -e '${loader.replaceAll("'", "'\\''")}'`,
  ];
  const result = execute("ssh", args, {
    input: JSON.stringify({ env: forwarded, keys, source: Buffer.from(source).toString("base64") }),
    encoding: "utf8",
    timeout: 120_000,
    maxBuffer: 16_384,
  });
  if (result.status !== 0 || result.error || result.signal) fail("remote_failed");
  let receipt;
  try {
    receipt = JSON.parse(result.stdout);
  } catch {
    fail("receipt_invalid");
  }
  for (const [name, value] of Object.entries(spec))
    if (receipt[name] !== value) fail("receipt_invalid");
  const booleans = {
    staged: true,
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
  };
  for (const [name, value] of Object.entries(booleans))
    if (receipt[name] !== value) fail("receipt_invalid");
  if (typeof receipt.changed !== "boolean") fail("receipt_invalid");
  return { ...spec, ...booleans, changed: receipt.changed };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    console.log(JSON.stringify(await runBinding(process.env)));
  } catch (error) {
    console.error(safeBindingError(error?.message));
    process.exitCode = 1;
  }
}
