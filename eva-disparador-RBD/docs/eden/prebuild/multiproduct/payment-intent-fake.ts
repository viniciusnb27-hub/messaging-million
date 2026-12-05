import { z } from "zod";

export const paymentPurposeSchema = z.enum([
  "FOOD_ORDER",
  "SAAS_SUBSCRIPTION",
  "PLAN_UPGRADE",
  "ADDON",
  "MANUAL_INVOICE",
  "OTHER",
]);

export const createPaymentIntentSchema = z.object({
  empresaId: z.string().uuid(),
  productId: z.string().uuid(),
  tenantId: z.string().uuid().nullable().optional(),
  businessUnitId: z.string().uuid().nullable().optional(),
  legalEntityId: z.string().uuid(),
  customerId: z.string().uuid().nullable().optional(),
  externalReference: z.string().min(1).max(160),
  amountCents: z.number().int().positive(),
  currency: z.literal("BRL"),
  purpose: paymentPurposeSchema,
  idempotencyKey: z.string().min(16).max(128),
  metadata: z.record(z.string(), z.unknown()).default({}),
});

export type CreatePaymentIntentInput = z.infer<typeof createPaymentIntentSchema>;

export type PaymentIntent = CreatePaymentIntentInput & {
  id: string;
  status: "created" | "pending" | "paid" | "failed" | "refunded" | "cancelled";
  provider: "fake" | "asaas" | "other";
  providerPaymentId: string | null;
  correlationId: string;
  createdAt: string;
  paidAt: string | null;
};

// Safe default for current EVA work: no network/provider.
export function createFakePaymentIntent(input: CreatePaymentIntentInput): PaymentIntent {
  const parsed = createPaymentIntentSchema.parse(input);
  const id = crypto.randomUUID();
  return {
    ...parsed,
    id,
    status: "created",
    provider: "fake",
    providerPaymentId: null,
    correlationId: crypto.randomUUID(),
    createdAt: new Date().toISOString(),
    paidAt: null,
  };
}
