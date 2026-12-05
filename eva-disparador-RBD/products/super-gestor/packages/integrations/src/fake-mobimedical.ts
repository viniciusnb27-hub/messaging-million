import type {
  BeneficiaryInput,
  ExternalBeneficiary,
  TelemedicineProvider,
  VerifiedTelemedicineEvent,
} from "./telemedicine-provider.js";

export class FakeMobiMedicalProvider implements TelemedicineProvider {
  readonly providerName = "fake-mobimedical";
  private readonly beneficiaries = new Map<string, ExternalBeneficiary>();
  private readonly idempotency = new Map<string, ExternalBeneficiary>();

  async provisionBeneficiary(input: BeneficiaryInput): Promise<ExternalBeneficiary> {
    const cached = this.idempotency.get(input.idempotencyKey);
    if (cached) return cached;

    const externalId = `fake_beneficiary_${crypto.randomUUID()}`;
    const result: ExternalBeneficiary = {
      externalId,
      status: "ACTIVE",
      firstAccessUrl: `http://localhost:8787/mock-telemedicine/${externalId}`,
    };
    this.beneficiaries.set(externalId, result);
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async updateBeneficiary(
    externalId: string,
    _input: Partial<BeneficiaryInput>,
  ): Promise<ExternalBeneficiary> {
    return this.getBeneficiaryStatus(externalId);
  }

  async suspendBeneficiary(externalId: string, _reason: string): Promise<ExternalBeneficiary> {
    return this.updateStatus(externalId, "SUSPENDED");
  }

  async reactivateBeneficiary(externalId: string): Promise<ExternalBeneficiary> {
    return this.updateStatus(externalId, "ACTIVE");
  }

  async cancelBeneficiary(externalId: string, _reason: string): Promise<ExternalBeneficiary> {
    return this.updateStatus(externalId, "CANCELLED");
  }

  async getBeneficiaryStatus(externalId: string): Promise<ExternalBeneficiary> {
    const beneficiary = this.beneficiaries.get(externalId);
    if (!beneficiary) throw new Error("Fake beneficiary not found.");
    return beneficiary;
  }

  async resendFirstAccess(externalId: string): Promise<{ delivered: boolean }> {
    await this.getBeneficiaryStatus(externalId);
    return { delivered: true };
  }

  async verifyWebhook(input: {
    headers: Record<string, string | undefined>;
    rawBody: Uint8Array;
  }): Promise<VerifiedTelemedicineEvent> {
    if (input.headers["x-fake-mobimedical-signature"] !== "valid") {
      throw new Error("Invalid fake MobiMedical signature.");
    }
    return JSON.parse(new TextDecoder().decode(input.rawBody)) as VerifiedTelemedicineEvent;
  }

  private async updateStatus(
    externalId: string,
    status: ExternalBeneficiary["status"],
  ): Promise<ExternalBeneficiary> {
    const current = await this.getBeneficiaryStatus(externalId);
    const updated: ExternalBeneficiary = { ...current, status };
    this.beneficiaries.set(externalId, updated);
    return updated;
  }
}
