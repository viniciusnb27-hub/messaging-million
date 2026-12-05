import { createEvent, type UUID } from "@yatta/domain";
import type { TelemedicineProvider } from "@yatta/integrations";
import type { PlatformCommandStore, PlatformQueryStore } from "./ports.js";

export class ProvisionTelemedicineUseCase {
  constructor(
    private readonly queries: PlatformQueryStore,
    private readonly commands: PlatformCommandStore,
    private readonly provider: TelemedicineProvider,
    private readonly encryptUrl: (value: string) => Promise<string>,
  ) {}

  async execute(orderId: UUID) {
    const context = await this.queries.getOrderContext(orderId);
    const members = await this.queries.listTelemedicineMembers(orderId);
    const results = [];

    for (const member of members) {
      const idempotencyKey = `telemedicine:${member.subscriptionId}:${member.personId}`;
      try {
        const external = await this.provider.provisionBeneficiary({
          idempotencyKey,
          subscriptionId: member.subscriptionId,
          personId: member.personId,
          fullName: member.fullName,
          ...(member.cpfToken ? { cpfToken: member.cpfToken } : {}),
        });

        await this.commands.recordTelemedicineProvisioning({
          organizationId: context.organizationId,
          subscriptionMemberId: member.subscriptionMemberId,
          provider: this.provider.providerName,
          externalId: external.externalId,
          idempotencyKey,
          status: external.status,
          ...(external.firstAccessUrl
            ? {
                firstAccessUrlCiphertext: await this.encryptUrl(external.firstAccessUrl),
              }
            : {}),
          providerPayload: {},
        });

        const event = createEvent({
          eventId: crypto.randomUUID(),
          eventType: "telemedicine.beneficiary.provisioned.v1",
          organizationId: context.organizationId,
          aggregateType: "subscription",
          aggregateId: member.subscriptionId,
          correlationId: context.correlationId,
          source: "PLATFORM",
          payload: {
            personId: member.personId,
            externalId: external.externalId,
            status: external.status,
          },
        });
        await this.commands.enqueueEvents([event]);
        results.push({ memberId: member.subscriptionMemberId, success: true, external });
      } catch (error) {
        const message = error instanceof Error ? error.message : "Provisioning failed.";
        const event = createEvent({
          eventId: crypto.randomUUID(),
          eventType: "telemedicine.provisioning.failed.v1",
          organizationId: context.organizationId,
          aggregateType: "subscription",
          aggregateId: member.subscriptionId,
          correlationId: context.correlationId,
          source: "PLATFORM",
          payload: {
            personId: member.personId,
            error: message,
          },
        });
        await this.commands.enqueueEvents([event]);
        results.push({
          memberId: member.subscriptionMemberId,
          success: false,
          error: message,
        });
      }
    }

    return results;
  }
}
