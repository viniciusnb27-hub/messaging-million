import { createHash } from "node:crypto";
import type {
  CreateEnvelopeInput,
  SignatureEnvelope,
  SignatureProvider,
  VerifiedSignatureEvent,
} from "./signature-provider.js";

export class FakeSignatureProvider implements SignatureProvider {
  readonly providerName = "fake-signature";
  private readonly envelopes = new Map<string, SignatureEnvelope>();
  private readonly idempotency = new Map<string, SignatureEnvelope>();

  async createEnvelope(input: CreateEnvelopeInput): Promise<SignatureEnvelope> {
    const cached = this.idempotency.get(input.idempotencyKey);
    if (cached) return cached;

    const externalId = `fake_envelope_${crypto.randomUUID()}`;
    const result: SignatureEnvelope = {
      externalId,
      status: "DRAFT",
      signingUrl: `http://localhost:8787/mock-sign/${externalId}`,
    };
    this.envelopes.set(externalId, result);
    this.idempotency.set(input.idempotencyKey, result);
    return result;
  }

  async sendEnvelope(externalId: string): Promise<SignatureEnvelope> {
    const envelope = await this.getEnvelope(externalId);
    const updated: SignatureEnvelope = { ...envelope, status: "SENT" };
    this.envelopes.set(externalId, updated);
    return updated;
  }

  async getEnvelope(externalId: string): Promise<SignatureEnvelope> {
    const envelope = this.envelopes.get(externalId);
    if (!envelope) throw new Error("Fake envelope not found.");
    return envelope;
  }

  async cancelEnvelope(externalId: string): Promise<SignatureEnvelope> {
    const envelope = await this.getEnvelope(externalId);
    const updated: SignatureEnvelope = { ...envelope, status: "CANCELLED" };
    this.envelopes.set(externalId, updated);
    return updated;
  }

  sign(externalId: string): SignatureEnvelope {
    const envelope = this.envelopes.get(externalId);
    if (!envelope) throw new Error("Fake envelope not found.");
    const updated: SignatureEnvelope = {
      ...envelope,
      status: "SIGNED",
      signedDocumentUrl: `http://localhost:8787/mock-documents/${externalId}/signed.pdf`,
      evidenceUrl: `http://localhost:8787/mock-documents/${externalId}/evidence.pdf`,
    };
    this.envelopes.set(externalId, updated);
    return updated;
  }

  async downloadSignedDocument(externalId: string): Promise<Uint8Array> {
    const envelope = await this.getEnvelope(externalId);
    if (envelope.status !== "SIGNED") throw new Error("Envelope is not signed.");
    return new TextEncoder().encode(`FAKE SIGNED PDF ${externalId}`);
  }

  async downloadEvidence(externalId: string): Promise<Uint8Array> {
    const envelope = await this.getEnvelope(externalId);
    if (envelope.status !== "SIGNED") throw new Error("Envelope is not signed.");
    const hash = createHash("sha256").update(externalId).digest("hex");
    return new TextEncoder().encode(`FAKE EVIDENCE ${hash}`);
  }

  async verifyWebhook(input: {
    headers: Record<string, string | undefined>;
    rawBody: Uint8Array;
  }): Promise<VerifiedSignatureEvent> {
    if (input.headers["x-fake-signature"] !== "valid") {
      throw new Error("Invalid fake signature webhook.");
    }
    return JSON.parse(new TextDecoder().decode(input.rawBody)) as VerifiedSignatureEvent;
  }
}
