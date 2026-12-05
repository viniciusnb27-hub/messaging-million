export interface SignatureSigner {
  name: string;
  email?: string;
  phone?: string;
  role: "CONTRACTING_PARTY" | "COMPANY_REPRESENTATIVE" | "WITNESS";
  authentication: "EMAIL" | "SMS_OTP" | "WHATSAPP_OTP" | "ADVANCED";
}

export interface CreateEnvelopeInput {
  idempotencyKey: string;
  contractId: string;
  documentName: string;
  documentBytes?: Uint8Array;
  documentUrl?: string;
  signers: SignatureSigner[];
  metadata?: Record<string, string>;
}

export interface SignatureEnvelope {
  externalId: string;
  status: "DRAFT" | "SENT" | "PARTIALLY_SIGNED" | "SIGNED" | "CANCELLED" | "EXPIRED";
  signingUrl?: string;
  evidenceUrl?: string;
  signedDocumentUrl?: string;
}

export interface VerifiedSignatureEvent {
  eventId: string;
  eventType: "ENVELOPE_SENT" | "SIGNER_SIGNED" | "ENVELOPE_SIGNED" | "ENVELOPE_CANCELLED";
  occurredAt: string;
  externalEnvelopeId: string;
  payload: Record<string, unknown>;
}

export interface SignatureProvider {
  readonly providerName: string;
  createEnvelope(input: CreateEnvelopeInput): Promise<SignatureEnvelope>;
  sendEnvelope(externalId: string): Promise<SignatureEnvelope>;
  getEnvelope(externalId: string): Promise<SignatureEnvelope>;
  cancelEnvelope(externalId: string): Promise<SignatureEnvelope>;
  downloadSignedDocument(externalId: string): Promise<Uint8Array>;
  downloadEvidence(externalId: string): Promise<Uint8Array>;
  verifyWebhook(input: {
    headers: Record<string, string | undefined>;
    rawBody: Uint8Array;
  }): Promise<VerifiedSignatureEvent>;
}
