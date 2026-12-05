import { describe, expect, it } from "vitest";
import { FakeMobiMedicalProvider } from "../src/fake-mobimedical.js";
import { FakeSignatureProvider } from "../src/fake-signature.js";

describe("integration fakes", () => {
  it("assina envelope", async () => {
    const provider = new FakeSignatureProvider();
    const envelope = await provider.createEnvelope({
      idempotencyKey: "env-1",
      contractId: "contract-1",
      documentName: "Contrato",
      signers: [
        {
          name: "Cliente Teste",
          email: "teste@example.com",
          role: "CONTRACTING_PARTY",
          authentication: "EMAIL",
        },
      ],
    });
    provider.sign(envelope.externalId);
    expect((await provider.getEnvelope(envelope.externalId)).status).toBe("SIGNED");
  });

  it("provisiona beneficiário sem dados clínicos", async () => {
    const provider = new FakeMobiMedicalProvider();
    const beneficiary = await provider.provisionBeneficiary({
      idempotencyKey: "beneficiary-1",
      subscriptionId: "subscription-1",
      personId: "person-1",
      fullName: "Pessoa Teste",
    });
    expect(beneficiary.status).toBe("ACTIVE");
  });
});
