/**
 * Pure, no-secret Finance V11 production readiness evaluator.
 *
 * The input is a redacted fact pack captured by an already-authorized C-Level
 * operator. This module never reads a provider credential, calls a provider,
 * creates a charge, or changes the sales activation state.
 */

const REQUIRED_GATES = [
  "production_webhook_singleton",
  "gateway_live_configuration",
  "legal_account_association",
  "inbox_worker_secret",
  "approved_active_offer",
  "acknowledged_live_sales",
];

const CANDIDATE_SHA = /^[0-9a-f]{40}$/i;

const hasText = (value) => typeof value === "string" && value.trim().length > 0;

function gate(key, passed, reason, evidence = []) {
  return { key, status: passed ? "PASS" : "BLOCKED", reason, evidence };
}

function safeEvidence(value) {
  if (!Array.isArray(value)) return [];
  return value
    .filter(
      (entry) =>
        typeof entry === "string" &&
        entry.length <= 255 &&
        /^[a-zA-Z0-9][a-zA-Z0-9_.:/-]*$/.test(entry) &&
        !/(?:secret|token|password|authorization|cookie|apikey|api[_-]?key)/i.test(entry),
    )
    .slice(0, 20);
}

function validIntegrityAttestation(attestation, adapterVerified) {
  if (!adapterVerified || !attestation || typeof attestation !== "object") return false;
  if (attestation.signatureVerified !== true) return false;
  if (attestation.verificationMethod !== "server-read-only-signature") return false;
  if (!CANDIDATE_SHA.test(String(attestation.candidateSha ?? ""))) return false;
  if (!hasText(attestation.sourceId) || attestation.sourceId.length > 255) return false;
  const capturedAt = Date.parse(String(attestation.capturedAt ?? ""));
  return Number.isFinite(capturedAt) && capturedAt <= Date.now();
}

/**
 * @param {unknown} factPack redacted, provider-free readiness facts
 * @param {{ verifiedAdapter?: boolean, adapterName?: string }} adapterContext
 */
export function evaluateFinanceProductionReadiness(factPack, adapterContext = {}) {
  const input = factPack && typeof factPack === "object" ? factPack : {};
  const webhook = input.webhook && typeof input.webhook === "object" ? input.webhook : {};
  const gateway = input.gateway && typeof input.gateway === "object" ? input.gateway : {};
  const legalAccount =
    input.legalAccount && typeof input.legalAccount === "object" ? input.legalAccount : {};
  const worker = input.worker && typeof input.worker === "object" ? input.worker : {};
  const offer = input.offer && typeof input.offer === "object" ? input.offer : {};
  const acknowledgement =
    input.liveSalesAcknowledgement && typeof input.liveSalesAcknowledgement === "object"
      ? input.liveSalesAcknowledgement
      : {};

  const connections = Array.isArray(webhook.productionConnections)
    ? webhook.productionConnections
    : [];
  const enabledConnections = connections.filter((entry) => entry?.enabled === true);
  const singleWebhook =
    webhook.environment === "production" &&
    connections.length === 1 &&
    enabledConnections.length === 1 &&
    enabledConnections[0]?.tokenConfigured === true &&
    hasText(enabledConnections[0]?.empresaId) &&
    hasText(enabledConnections[0]?.accountRef);
  const webhookEmpresaId = enabledConnections[0]?.empresaId;
  const webhookAccountRef = enabledConnections[0]?.accountRef;

  const gatewayMatches =
    gateway.provider === "asaas" &&
    gateway.mode === "live" &&
    hasText(gateway.empresaId) &&
    hasText(gateway.accountRef) &&
    gateway.empresaId === webhookEmpresaId &&
    gateway.accountRef === webhookAccountRef;

  const legalMatches =
    legalAccount.verified === true &&
    legalAccount.accountAssociationVerified === true &&
    legalAccount.empresaId === webhookEmpresaId &&
    legalAccount.accountRef === webhookAccountRef;

  const offerApproved =
    offer.active === true &&
    offer.approved === true &&
    offer.bindingCommandStatus === "EXECUTED" &&
    offer.bindingEventRecorded === true &&
    offer.offerHashMatches === true &&
    offer.legalIdentityHashMatches === true &&
    offer.productStatus === "active" &&
    offer.salesEnabled === true &&
    offer.billingEnabled === true &&
    hasText(offer.offerId) &&
    hasText(offer.bindingCommandId);

  const acknowledged =
    acknowledgement.acknowledged === true &&
    acknowledgement.actorIsCLevel === true &&
    hasText(acknowledgement.commandId) &&
    hasText(acknowledgement.eventId) &&
    hasText(acknowledgement.reason);

  const gates = [
    gate(
      "production_webhook_singleton",
      singleWebhook,
      singleWebhook
        ? "exactly one enabled production webhook connection is configured"
        : "exactly one enabled production webhook connection with a configured server token is required",
      safeEvidence(webhook.evidence),
    ),
    gate(
      "gateway_live_configuration",
      gatewayMatches,
      gatewayMatches
        ? "Asaas live mode and account mapping match the webhook authority"
        : "Asaas live mode and the account mapping must match the singleton webhook authority",
      safeEvidence(gateway.evidence),
    ),
    gate(
      "legal_account_association",
      legalMatches,
      legalMatches
        ? "verified legal identity is associated with the same empresa and Asaas account"
        : "verified legal identity and explicit empresa/Asaas account association are required",
      safeEvidence(legalAccount.evidence),
    ),
    gate(
      "inbox_worker_secret",
      worker.secretPresent === true,
      worker.secretPresent === true
        ? "inbox worker secret presence is attested without exposing its value"
        : "EVA_ASAAS_INBOX_WORKER_SECRET presence must be attested without including the secret",
      safeEvidence(worker.evidence),
    ),
    gate(
      "approved_active_offer",
      offerApproved,
      offerApproved
        ? "Finance V11 offer, product, command and event receipts are active and aligned"
        : "an active approved offer with matching command/event/legal/product receipts is required",
      safeEvidence(offer.evidence),
    ),
    gate(
      "acknowledged_live_sales",
      acknowledged,
      acknowledged
        ? "C-Level live-sales acknowledgement has an auditable command/event receipt"
        : "explicit C-Level live-sales acknowledgement with reason and command/event receipts is required",
      safeEvidence(acknowledgement.evidence),
    ),
  ];

  const defaultOff = input.externalEffectsEnabled !== true && input.salesActivationEnabled !== true;
  if (!defaultOff) {
    gates.push(
      gate(
        "default_off_safety",
        false,
        "readiness checks never enable sales or external effects; both activation flags must remain false",
      ),
    );
  }

  const integrityVerified = validIntegrityAttestation(
    input.integrityAttestation,
    adapterContext.verifiedAdapter === true &&
      adapterContext.adapterName === "server-read-only-integrity",
  );
  if (!integrityVerified) {
    gates.push(
      gate(
        "integrity_attestation",
        false,
        "raw fact packs are assessment-only; a verified server read-only integrity adapter is required",
      ),
    );
  }

  const blockers = gates.filter((item) => item.status === "BLOCKED").map((item) => item.key);
  const status = integrityVerified
    ? blockers.length === 0
      ? "READY"
      : "BLOCKED"
    : "EVIDENCE_UNVERIFIED";
  return {
    schemaVersion: 1,
    status,
    activationEligible: integrityVerified && blockers.length === 0,
    salesActivation: "OFF",
    externalEffects: false,
    requiredGates: REQUIRED_GATES,
    blockers,
    gates,
    audit: {
      actor: "C_LEVEL_FINANCE_GOVERNANCE",
      authority: "Finance V11 commands/events",
      providerCalls: false,
      chargesCreated: false,
      secretsReturned: false,
      integrityVerified,
      integrityAttestation: integrityVerified
        ? {
            candidateSha: input.integrityAttestation.candidateSha,
            capturedAt: input.integrityAttestation.capturedAt,
            sourceId: input.integrityAttestation.sourceId,
          }
        : null,
      evidenceRefs: safeEvidence(input.evidenceRefs),
    },
  };
}

export { REQUIRED_GATES };
