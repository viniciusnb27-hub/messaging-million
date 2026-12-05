import { describe, expect, it } from "vitest";
import { evaluateFinanceProductionReadiness } from "../../scripts/lib/finance-production-readiness.mjs";

const complete = {
  webhook: {
    environment: "production",
    productionConnections: [
      {
        enabled: true,
        tokenConfigured: true,
        empresaId: "empresa-1",
        accountRef: "asaas-account-1",
      },
    ],
  },
  gateway: {
    provider: "asaas",
    mode: "live",
    empresaId: "empresa-1",
    accountRef: "asaas-account-1",
  },
  legalAccount: {
    verified: true,
    accountAssociationVerified: true,
    empresaId: "empresa-1",
    accountRef: "asaas-account-1",
  },
  worker: { secretPresent: true },
  offer: {
    offerId: "offer-1",
    active: true,
    approved: true,
    bindingCommandId: "command-1",
    bindingCommandStatus: "EXECUTED",
    bindingEventRecorded: true,
    offerHashMatches: true,
    legalIdentityHashMatches: true,
    productStatus: "active",
    salesEnabled: true,
    billingEnabled: true,
  },
  liveSalesAcknowledgement: {
    acknowledged: true,
    actorIsCLevel: true,
    commandId: "command-2",
    eventId: "event-2",
    reason: "approved controlled live sales",
  },
  salesActivationEnabled: false,
  externalEffectsEnabled: false,
  integrityAttestation: {
    candidateSha: "63032a80c3a15dad4d57174bf9502ec7526a8521",
    capturedAt: "2026-09-19T12:00:00.000Z",
    sourceId: "server-read-only-fact-pack-1",
    signatureVerified: true,
    verificationMethod: "server-read-only-signature",
  },
};

const verifiedAdapter = {
  verifiedAdapter: true,
  adapterName: "server-read-only-integrity",
} as const;

describe("Finance V11 production readiness command", () => {
  it("returns a C-Level auditable READY result without activation", () => {
    const result = evaluateFinanceProductionReadiness(complete, verifiedAdapter);
    expect(result.status).toBe("READY");
    expect(result.activationEligible).toBe(true);
    expect(result.salesActivation).toBe("OFF");
    expect(result.externalEffects).toBe(false);
    expect(result.audit).toMatchObject({
      actor: "C_LEVEL_FINANCE_GOVERNANCE",
      providerCalls: false,
      chargesCreated: false,
      secretsReturned: false,
    });
  });

  it("blocks ambiguous webhook mappings and never emits secret material", () => {
    const result = evaluateFinanceProductionReadiness(
      {
        ...complete,
        webhook: {
          ...complete.webhook,
          productionConnections: [
            ...complete.webhook.productionConnections,
            { enabled: true, tokenConfigured: true, empresaId: "empresa-2", accountRef: "asaas-2" },
          ],
        },
        worker: { secretPresent: false, secret: "must-not-be-read" },
      },
      verifiedAdapter,
    );
    expect(result.status).toBe("BLOCKED");
    expect(result.blockers).toContain("production_webhook_singleton");
    expect(result.blockers).toContain("inbox_worker_secret");
    expect(JSON.stringify(result)).not.toMatch(/must-not-be-read|tokenConfigured|secretPresent/);
  });

  it("retains only non-sensitive evidence references", () => {
    const result = evaluateFinanceProductionReadiness({
      ...complete,
      evidenceRefs: ["receipt/asaas-20260919", "authorization=Bearer-secret", "provider-token-123"],
    });
    expect(result.audit.evidenceRefs).toEqual(["receipt/asaas-20260919"]);
    expect(JSON.stringify(result)).not.toMatch(/Bearer-secret|provider-token-123/);
  });

  it("fails closed if a caller tries to turn on sales or external effects", () => {
    const result = evaluateFinanceProductionReadiness(
      {
        ...complete,
        salesActivationEnabled: true,
        externalEffectsEnabled: true,
      },
      verifiedAdapter,
    );
    expect(result.status).toBe("BLOCKED");
    expect(result.blockers).toContain("default_off_safety");
    expect(result.salesActivation).toBe("OFF");
    expect(result.externalEffects).toBe(false);
  });

  it("keeps raw JSON assessment-only even when signatureVerified is forged in the pack", () => {
    const result = evaluateFinanceProductionReadiness(complete);
    expect(result.status).toBe("EVIDENCE_UNVERIFIED");
    expect(result.activationEligible).toBe(false);
    expect(result.blockers).toContain("integrity_attestation");
    expect(result.audit.integrityVerified).toBe(false);
  });
});
