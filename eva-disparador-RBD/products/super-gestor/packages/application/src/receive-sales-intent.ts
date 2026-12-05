import { salesIntentSchema, type SalesIntentInput, type UUID } from "@yatta/domain";
import type { DataProtector, PlatformCommandStore } from "./ports.js";

export class ReceiveSalesIntentUseCase {
  constructor(
    private readonly commands: PlatformCommandStore,
    private readonly protector: DataProtector,
  ) {}

  async execute(
    organizationId: UUID,
    rawInput: unknown,
  ): Promise<{ duplicate: boolean; salesIntentId: UUID }> {
    const input: SalesIntentInput = salesIntentSchema.parse(rawInput);
    const encryptedContact = await this.protector.encrypt({
      phone: input.customer.phone,
      email: input.customer.email ?? null,
    });

    const result = await this.commands.receiveSalesIntent({
      organizationId,
      externalEventId: input.externalEventId,
      externalLeadId: input.externalLeadId,
      externalSellerId: input.externalSellerId,
      ...(input.externalCampaignId ? { externalCampaignId: input.externalCampaignId } : {}),
      customerName: input.customer.name,
      customerContactMasked: this.protector.maskPhone(input.customer.phone),
      encryptedCustomerContact: encryptedContact,
      interestedProducts: input.interestedProducts,
      metadata: input.metadata,
    });

    return {
      duplicate: result.duplicate,
      salesIntentId: result.intent.id,
    };
  }
}
