export interface BeneficiaryInput {
  idempotencyKey: string;
  subscriptionId: string;
  personId: string;
  fullName: string;
  cpfToken?: string;
  birthDate?: string;
  email?: string;
  phone?: string;
  metadata?: Record<string, string>;
}

export interface ExternalBeneficiary {
  externalId: string;
  status: "PENDING" | "ACTIVE" | "SUSPENDED" | "CANCELLED" | "ERROR";
  firstAccessUrl?: string;
  errorCode?: string;
}

export interface VerifiedTelemedicineEvent {
  eventId: string;
  eventType:
    | "BENEFICIARY_ACTIVE"
    | "BENEFICIARY_SUSPENDED"
    | "BENEFICIARY_CANCELLED"
    | "PROVISIONING_FAILED";
  occurredAt: string;
  externalBeneficiaryId: string;
  payload: Record<string, unknown>;
}

export interface TelemedicineProvider {
  readonly providerName: string;
  provisionBeneficiary(input: BeneficiaryInput): Promise<ExternalBeneficiary>;
  updateBeneficiary(
    externalId: string,
    input: Partial<BeneficiaryInput>,
  ): Promise<ExternalBeneficiary>;
  suspendBeneficiary(externalId: string, reason: string): Promise<ExternalBeneficiary>;
  reactivateBeneficiary(externalId: string): Promise<ExternalBeneficiary>;
  cancelBeneficiary(externalId: string, reason: string): Promise<ExternalBeneficiary>;
  getBeneficiaryStatus(externalId: string): Promise<ExternalBeneficiary>;
  resendFirstAccess(externalId: string): Promise<{ delivered: boolean }>;
  verifyWebhook(input: {
    headers: Record<string, string | undefined>;
    rawBody: Uint8Array;
  }): Promise<VerifiedTelemedicineEvent>;
}
