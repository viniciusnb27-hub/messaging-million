import { createEvent, type UUID } from "@yatta/domain";
import type { SignatureProvider } from "@yatta/integrations";
import type { PlatformCommandStore } from "./ports.js";

export class RequestSignatureUseCase {
  constructor(
    private readonly commands: PlatformCommandStore,
    private readonly provider: SignatureProvider,
    private readonly encryptUrl: (value: string) => Promise<string>,
  ) {}

  async execute(input: {
    organizationId: UUID;
    contractId: UUID;
    correlationId: UUID;
    documentName: string;
    documentUrl: string;
    signer: {
      name: string;
      email?: string;
      phone?: string;
      authentication: "EMAIL" | "SMS_OTP" | "WHATSAPP_OTP" | "ADVANCED";
    };
  }) {
    const idempotencyKey = `signature:${input.contractId}`;
    const signer = {
      name: input.signer.name,
      role: "CONTRACTING_PARTY" as const,
      authentication: input.signer.authentication,
      ...(input.signer.email ? { email: input.signer.email } : {}),
      ...(input.signer.phone ? { phone: input.signer.phone } : {}),
    };

    const envelope = await this.provider.createEnvelope({
      idempotencyKey,
      contractId: input.contractId,
      documentName: input.documentName,
      documentUrl: input.documentUrl,
      signers: [signer],
    });
    const sent = await this.provider.sendEnvelope(envelope.externalId);

    await this.commands.storeSignatureEnvelope({
      organizationId: input.organizationId,
      contractId: input.contractId,
      provider: this.provider.providerName,
      externalId: sent.externalId,
      idempotencyKey,
      status: sent.status,
      ...(sent.signingUrl ? { signingUrlCiphertext: await this.encryptUrl(sent.signingUrl) } : {}),
      providerPayload: {},
    });

    await this.commands.enqueueEvents([
      createEvent({
        eventId: crypto.randomUUID(),
        eventType: "contract.signature.requested.v1",
        organizationId: input.organizationId,
        aggregateType: "contract",
        aggregateId: input.contractId,
        correlationId: input.correlationId,
        source: "PLATFORM",
        payload: {
          provider: this.provider.providerName,
          externalEnvelopeId: sent.externalId,
          status: sent.status,
        },
      }),
    ]);

    return sent;
  }
}
