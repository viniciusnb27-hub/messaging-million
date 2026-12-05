import { createHash, randomBytes } from "node:crypto";

export const SCOPE = Object.freeze({
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
});
export const PROJECT = "cuzhggjtfamlhdvbzafj";
export const fail = (code) => {
  throw new Error(`patient_finance_${code}`);
};
export const fingerprint = (value) =>
  createHash("sha256")
    .update(typeof value === "string" ? value : JSON.stringify(value))
    .digest("hex");

export function parseRuntime(text) {
  const values = {};
  for (const line of text.split(/\r?\n/)) {
    if (!line.trim() || line.trim().startsWith("#")) continue;
    const match = /^([A-Z][A-Z0-9_]*)=(.*)$/.exec(line);
    if (!match || Object.hasOwn(values, match[1])) fail("runtime_invalid");
    values[match[1]] = match[2];
  }
  if (values.SUPABASE_URL !== `https://${PROJECT}.supabase.co`) fail("project_mismatch");
  return values;
}

export function patchRuntime(text, updates) {
  parseRuntime(text);
  const remaining = new Map(Object.entries(updates));
  const lines = text.split(/\r?\n/).map((line) => {
    const key = /^([A-Z][A-Z0-9_]*)=/.exec(line)?.[1];
    if (!remaining.has(key)) return line;
    const value = remaining.get(key);
    if (typeof value !== "string" || /[\r\n\0]/.test(value)) fail("runtime_value_invalid");
    remaining.delete(key);
    return `${key}=${value}`;
  });
  for (const [key, value] of remaining) {
    if (!/^[A-Z][A-Z0-9_]*$/.test(key) || typeof value !== "string" || /[\r\n\0]/.test(value))
      fail("runtime_value_invalid");
    lines.push(`${key}=${value}`);
  }
  return lines.join("\n").replace(/\n*$/, "\n");
}

// LSX exposes no read-only probe for "Permitir que a clínica inative pacientes";
// the only check is POST toggle-patient-status, which mutates a real patient.
// The owner therefore chooses one of two explicit, recorded paths.
export const SUSPENSION_MODES = Object.freeze({
  owner_attested_lsx_permission: Object.freeze({
    runtime: "provider_toggle",
    attestation: "CONFIRMO QUE A LSX HABILITOU A INATIVACAO DE PACIENTES DA MOBIMEDICAL",
  }),
  manual_review_without_lsx_inactivation: Object.freeze({
    runtime: "manual_review",
    attestation: "ACEITO SUSPENSAO MANUAL SEM INATIVACAO NA LSX",
  }),
});
const ATTESTATION_MAX_AGE_DAYS = 30;
const UUID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

function saoPauloDate(now) {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

/** Owner-chosen clinic suspension path. Returns blockers, never throws on input. */
export function clinicSuspensionDecision(input, ownerReferenceId, now = new Date()) {
  const mode = input?.mode || "not_selected";
  if (mode === "not_selected") return { selected: false, blockers: [] };
  const selected = SUSPENSION_MODES[mode];
  const date = input?.date ?? "";
  const parsed = /^\d{4}-\d\d-\d\d$/.test(date) ? Date.parse(`${date}T12:00:00Z`) : NaN;
  const today = Date.parse(`${saoPauloDate(now)}T12:00:00Z`);
  if (
    !selected ||
    input?.attestation !== selected.attestation ||
    !UUID.test(ownerReferenceId ?? "") ||
    !Number.isFinite(parsed) ||
    new Date(parsed).toISOString().slice(0, 10) !== date ||
    parsed > today ||
    today - parsed > ATTESTATION_MAX_AGE_DAYS * 86_400_000
  )
    return { selected: false, blockers: ["lsx_owner_attestation_invalid"] };
  const record = {
    mode,
    runtimeMode: selected.runtime,
    attestation: selected.attestation,
    ownerReferenceId,
    attestationDate: date,
    source: "protected_production_workflow_dispatch",
  };
  return {
    selected: true,
    blockers: [],
    record: { ...record, attestationHash: fingerprint(record) },
  };
}

function json(value, fallback) {
  if (value === undefined) return fallback;
  try {
    return JSON.parse(value);
  } catch {
    return fail("configuration_invalid");
  }
}

export function activationPlan(runtime, provider, suspensionMode = "provider_toggle") {
  if (!["provider_toggle", "manual_review"].includes(suspensionMode)) fail("plan_invalid");
  // Runtime holds the recoverable source values. The Management API exposes
  // only digests; absence of a recoverable existing value is never rotation GO.
  const connections = json(runtime.EVA_ASAAS_WEBHOOK_CONNECTIONS, []);
  if (!Array.isArray(connections) || connections.length > 64) fail("connection_invalid");
  if (
    connections.some(
      (entry) =>
        !entry ||
        Array.isArray(entry) ||
        !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(entry.empresaId ?? "") ||
        typeof entry.enabled !== "boolean" ||
        !["production", "sandbox"].includes(entry.environment) ||
        ![entry.token, entry.accountRef].every(
          (value) => typeof value === "string" && /^[^\s\p{Cc}]{1,255}$/u.test(value),
        ),
    )
  )
    fail("connection_invalid");
  const production = connections.filter((entry) => entry?.environment === "production");
  for (const field of ["token", "accountRef", "empresaId"])
    if (new Set(production.map((entry) => entry[field])).size !== production.length)
      fail("connection_ambiguous");
  const selected = production.filter((entry) => entry.empresaId === SCOPE.empresaId);
  if (
    selected.length !== 1 ||
    typeof selected[0].token !== "string" ||
    selected[0].token.length < 16 ||
    typeof selected[0].accountRef !== "string" ||
    !/^[^\s\p{Cc}]{1,255}$/u.test(selected[0].accountRef) ||
    production.some((entry) => entry.empresaId !== SCOPE.empresaId && entry.enabled)
  )
    fail("connection_scope_unverified");
  if (
    provider.accountRef !== selected[0].accountRef ||
    provider.webhookTokenHash !== fingerprint(selected[0].token)
  )
    fail("provider_connection_mismatch");
  const authorizations = json(runtime.EVA_ASAAS_CHECKOUT_AUTHORIZATIONS, []);
  if (
    !Array.isArray(authorizations) ||
    authorizations.length > 31 ||
    authorizations.some(
      (entry) =>
        !entry ||
        Object.keys(entry).length !== 3 ||
        typeof entry.enabled !== "boolean" ||
        !/^[0-9a-f-]{36}$/.test(entry.empresaId ?? "") ||
        !/^[A-Z0-9_:-]{1,64}$/.test(entry.productCode ?? ""),
    )
  )
    fail("checkout_authorizations_invalid");
  const matching = authorizations.filter(
    (entry) => entry.empresaId === SCOPE.empresaId && entry.productCode === "MOBIMEDICAL",
  );
  if (
    matching.length > 1 ||
    authorizations.some((entry) => entry.enabled && !matching.includes(entry))
  )
    fail("checkout_scope_conflict");
  const scoped = { enabled: true, ...SCOPE, accountRef: selected[0].accountRef };
  for (const [key, desired] of [
    ["EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION", scoped],
    ["EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION", { enabled: true, ...SCOPE }],
  ]) {
    const existing = json(runtime[key], null);
    if (
      existing &&
      (existing.empresaId !== desired.empresaId ||
        existing.productId !== desired.productId ||
        (desired.accountRef && existing.accountRef !== desired.accountRef))
    )
      fail("existing_scope_conflict");
  }
  const token = runtime.EVA_ASAAS_INBOX_WORKER_SECRET || randomBytes(48).toString("base64url");
  if (token.length < 32) fail("worker_secret_invalid");
  return [
    {
      name: "consumers",
      values: {
        EVA_ASAAS_ENVIRONMENT: "production",
        EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify(
          connections.map((entry) => (entry === selected[0] ? { ...entry, enabled: true } : entry)),
        ),
        EVA_ASAAS_INBOX_WORKER_SECRET: token,
        EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION: JSON.stringify(scoped),
        EVA_ASAAS_INBOX_WORKER_ENABLED: "true",
        EVA_CLINIC_REAL_EFFECTS: "1",
        EVA_CLINIC_FINANCIAL_SYNC_ENABLED: "true",
        EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION: JSON.stringify({ enabled: true, ...SCOPE }),
        EVA_CLINIC_SUSPENSION_MODE: suspensionMode,
      },
    },
    {
      name: "checkout",
      values: {
        EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: JSON.stringify([
          ...authorizations.filter((entry) => !matching.includes(entry)),
          { empresaId: SCOPE.empresaId, productCode: "MOBIMEDICAL", enabled: true },
        ]),
        EVA_ASAAS_CHECKOUT_ENABLED: "true",
      },
    },
  ];
}

/** All adapters are concrete server boundaries, never JSON assertion inputs.
 * No provider mutation is performed by this orchestrator. */
export async function runActivation(
  { mode = "preflight", sha, confirmation, reason, suspension: suspensionInput },
  io,
) {
  if (!["preflight", "activate"].includes(mode) || !/^[a-f0-9]{40}$/.test(sha ?? ""))
    fail("request_invalid");
  if (
    mode === "activate" &&
    (confirmation !== "ENABLE_MOBIMEDICAL_FINANCE_ONLY" ||
      typeof reason !== "string" ||
      reason.length < 8 ||
      reason.length > 300 ||
      /[\x00-\x1f\x7f]/.test(reason))
  )
    fail("authorization_required");
  const operatorGitHub = await io.verifyRelease(sha);
  let text = await io.readRuntime();
  const runtime = parseRuntime(text);
  const database = await io.readDatabase();
  const provider = await io.readProvider(runtime, database);
  const blockers = [...(database.blockers ?? []), ...(provider.blockers ?? [])];
  if (database.databaseReady !== true && blockers.length === 0) blockers.push("database_not_ready");
  const clinic = await io.readClinicPermission(database);
  blockers.push(...(clinic.blockers ?? []));
  const suspension = clinicSuspensionDecision(
    suspensionInput,
    operatorGitHub?.ownerReferenceId,
    io.now?.() ?? new Date(),
  );
  blockers.push(...suspension.blockers);
  // A machine-verified provider permission is never available today; the
  // owner's recorded decision is the only other accepted basis.
  if (clinic.verified !== true && !suspension.selected && !suspension.blockers.length)
    blockers.push("lsx_inactivation_permission_unverified");
  const clinicSuspension = suspension.selected
    ? suspension.record
    : clinic.verified === true
      ? { mode: "provider_verified", runtimeMode: "provider_toggle" }
      : null;
  if (blockers.some((code) => typeof code !== "string" || !/^[a-z][a-z0-9_]{0,95}$/.test(code)))
    fail("preflight_evidence_invalid");
  blockers.splice(0, blockers.length, ...new Set(blockers));
  const receipt = {
    schemaVersion: 1,
    releaseSha: sha,
    ...SCOPE,
    mode,
    blockers,
    status: "BLOCKED",
    stages: [],
    providerWritesInvokedByRunner: false,
    workerEffectsMayRun: false,
    chargesCreated: false,
    patientCreated: false,
    activationProven: false,
    operatorGitHub: operatorGitHub
      ? {
          authority: operatorGitHub.authority,
          repository: operatorGitHub.repository,
          runId: operatorGitHub.runId,
          runAttempt: operatorGitHub.runAttempt,
          actor: operatorGitHub.actor,
          triggeringActor: operatorGitHub.triggeringActor,
        }
      : null,
    ownerApprovalReference: operatorGitHub?.ownerReferenceId
      ? {
          ownerReferenceId: operatorGitHub.ownerReferenceId,
          authority: "owner_reference_only_not_operator_authentication",
          ownerReferenceIsOperatorAuthentication: false,
        }
      : null,
    operationalAuthorization: {
      confirmation: mode === "activate" ? confirmation : null,
      reason: reason ?? null,
      source: "protected_production_workflow_dispatch",
      billingAcknowledgementIsOperationalAuthorization: false,
    },
    // Recorded verbatim so C-Level can see which suspension path the owner chose.
    clinicSuspension,
    evidence: {
      databaseReady: database.databaseReady === true,
      scopedWorkerReady: database.scopedWorkerReady === true,
      billingAcknowledgementCommandId: database.billingAcknowledgementCommandId ?? null,
      catalog: database.catalog ?? [],
      legalIdentityHash: database.legalIdentityHash ?? null,
      clinicConfigHash: database.clinicConfigHash ?? null,
      providerReadVerified: provider.blockers?.length === 0 && Boolean(provider.evidenceHash),
      providerEvidenceHash: provider.evidenceHash ?? null,
      // "provider_hides_token": Asaas did not return authToken; the first real
      // event accepted by asaas-webhook is the proof that the token matches.
      providerWebhookTokenProof: provider.webhookTokenProof ?? null,
      clinicPermissionVerified: clinic.verified === true,
      clinicPermissionOwnerAttested: clinicSuspension?.mode === "owner_attested_lsx_permission",
      clinicCredentialPresent: clinic.credentialPresent === true,
    },
  };
  if (blockers.length) {
    await io.receipt(receipt);
    if (mode === "activate") fail("preflight_blocked");
    return receipt;
  }
  const plan = activationPlan(runtime, provider, clinicSuspension.runtimeMode);
  let inventory = await io.secretInventory();
  const recovery = await io.readRecovery?.();
  const recovering =
    recovery?.releaseSha === sha &&
    recovery?.empresaId === SCOPE.empresaId &&
    recovery?.productId === SCOPE.productId &&
    recovery?.hostFingerprint === fingerprint(text) &&
    recovery?.desiredDigests &&
    recovery?.previousInventory &&
    Object.keys({ ...inventory, ...recovery.previousInventory }).every(
      (key) =>
        inventory[key] === recovery.previousInventory[key] ||
        (Object.hasOwn(recovery.desiredDigests, key) &&
          inventory[key] === recovery.desiredDigests[key]),
    );
  for (const phase of plan)
    for (const [name, value] of Object.entries(phase.values)) {
      // The key name (never its value) tells the operator which line to recover.
      if (inventory[name] && runtime[name] === undefined)
        fail(`existing_secret_recovery_required_${name.toLowerCase()}`);
      if (
        inventory[name] &&
        inventory[name] !== fingerprint(runtime[name]) &&
        !(recovering && recovery.desiredDigests[name] === fingerprint(runtime[name]))
      )
        fail(`host_edge_secret_drift_${name.toLowerCase()}`);
      if (typeof value !== "string") fail("plan_invalid");
    }
  receipt.status = "PREFLIGHT_PASSED";
  receipt.plan = plan.map(({ name, values }) => ({ name, keys: Object.keys(values) }));
  await io.receipt(receipt);
  if (mode === "preflight") return receipt;
  for (const phase of plan) {
    await io.verifyRelease(sha);
    if (
      fingerprint(await io.readRuntime()) !== fingerprint(text) ||
      fingerprint(await io.secretInventory()) !== fingerprint(inventory)
    )
      fail("configuration_drift");
    // Recheck current legal/catalog/ack authority immediately before each write.
    if (fingerprint(await io.readDatabase()) !== fingerprint(database)) fail("database_drift");
    const changed = Object.fromEntries(
      Object.entries(phase.values).filter(([key, value]) => inventory[key] !== fingerprint(value)),
    );
    const next = patchRuntime(text, phase.values);
    const hostChanged = next !== text;
    await io.saveRecovery?.({
      schemaVersion: 1,
      releaseSha: sha,
      ...SCOPE,
      phase: phase.name,
      clinicSuspension,
      hostFingerprint: fingerprint(next),
      desiredDigests: Object.fromEntries(
        Object.entries(phase.values).map(([key, value]) => [key, fingerprint(value)]),
      ),
      previousHostDigests: Object.fromEntries(
        Object.keys(phase.values).map((key) => [
          key,
          parseRuntime(text)[key] === undefined ? null : fingerprint(parseRuntime(text)[key]),
        ]),
      ),
      previousInventory: inventory,
    });
    // Durable host staging precedes Edge writes, preserving a generated worker
    // secret across interruption. The scheduler must reload only after Edge proof.
    await io.compareAndSwapRuntime(
      fingerprint(text),
      next,
      phase.values,
      recovering ? recovery : null,
    );
    text = next;
    receipt.stages.push({ name: phase.name, state: "HOST_STAGED" });
    await io.receipt(receipt);
    if (phase.name === "consumers") {
      // Enabling/reloading consumers can release queued authorized LSX work.
      // The absence of direct provider calls is not a claim of zero downstream
      // effects, including when the subsequent runtime verification fails.
      receipt.workerEffectsMayRun = true;
      await io.receipt(receipt);
    }
    if (Object.keys(changed).length) await io.setSecrets(changed, inventory);
    const previousInventory = inventory;
    inventory = await io.secretInventory();
    const changedKeys = new Set(Object.keys(phase.values));
    const untouched = (items) =>
      Object.fromEntries(Object.entries(items).filter(([key]) => !changedKeys.has(key)));
    if (fingerprint(untouched(inventory)) !== fingerprint(untouched(previousInventory)))
      fail("unrelated_secret_drift");
    if (Object.entries(phase.values).some(([key, value]) => inventory[key] !== fingerprint(value)))
      fail("edge_readback_failed");
    let reload = hostChanged || Object.keys(changed).length > 0;
    if (!reload) {
      try {
        await io.verifyRuntime(sha, phase.values);
      } catch (error) {
        if (error?.message !== "patient_finance_runtime_readback_failed") throw error;
        reload = true;
      }
    }
    if (reload) await io.reloadRuntime(sha, phase.name);
    await io.verifyRuntime(sha, phase.values);
    receipt.stages.at(-1).state = "VERIFIED";
    await io.receipt(receipt);
  }
  receipt.status = "ACTIVATED";
  receipt.activationProven = true;
  await io.receipt(receipt);
  await io.clearRecovery?.();
  return receipt;
}
