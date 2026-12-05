import {
  calculateCommission,
  calculateQuote,
  calculateSplit,
  createEvent,
  formatBRL,
  type PricingComponent,
} from "@yatta/domain";
import {
  FakeEvaConnector,
  FakeMobiMedicalProvider,
  FakePaglogProvider,
  FakeSignatureProvider,
} from "@yatta/integrations";

const organizationId = "10000000-0000-4000-8000-000000000001";
const correlationId = crypto.randomUUID();
const orderId = crypto.randomUUID();
const contractId = crypto.randomUUID();

const components: PricingComponent[] = [
  {
    id: crypto.randomUUID(),
    code: "FUNERAL_ADHESION",
    productCode: "FUNERAL",
    label: "Adesão funeral por vida",
    type: "INSTALLMENT_PER_PERSON",
    amountCents: 50_000n,
    installments: 10,
    required: true,
    selectedByDefault: true,
  },
  {
    id: crypto.randomUUID(),
    code: "FUNERAL_MAINTENANCE",
    productCode: "FUNERAL",
    label: "Manutenção mensal",
    type: "RECURRING_PERCENTAGE_OF_BASE",
    basisPoints: 100,
    baseComponentCode: "FUNERAL_ADHESION",
    required: true,
    selectedByDefault: true,
  },
  {
    id: crypto.randomUUID(),
    code: "TELEMEDICINE_MONTHLY",
    productCode: "TELEMEDICINE",
    label: "Telemedicina",
    type: "RECURRING_PER_PERSON",
    amountCents: 3_990n,
    appliesToRoles: ["TELEMEDICINE_BENEFICIARY"],
    required: true,
    selectedByDefault: true,
  },
];

const quote = calculateQuote(components, {
  beneficiaries: [
    {
      personId: crypto.randomUUID(),
      roles: ["PRIMARY_HOLDER", "TELEMEDICINE_BENEFICIARY"],
      billable: true,
      funeralCovered: true,
      telemedicineCovered: true,
    },
    {
      personId: crypto.randomUUID(),
      roles: ["DEPENDENT", "TELEMEDICINE_BENEFICIARY"],
      billable: true,
      funeralCovered: true,
      telemedicineCovered: true,
    },
  ],
  selectedComponentCodes: components.map((component) => component.code),
});

const funeralFirstCycle = quote.lines
  .filter((line) => line.productCode === "FUNERAL")
  .reduce(
    (sum, line) =>
      sum +
      (line.cadence === "INSTALLMENT"
        ? line.totalAmountCents / BigInt(line.installments)
        : line.totalAmountCents),
    0n,
  );

const telemedicineFirstCycle = quote.lines
  .filter((line) => line.productCode === "TELEMEDICINE")
  .reduce((sum, line) => sum + line.totalAmountCents, 0n);

const allocations = [
  ...calculateSplit("FUNERAL", funeralFirstCycle, {
    id: "funeral",
    version: 1,
    items: [
      {
        recipientCode: "LUTO_CRUZEIRO",
        productCode: "FUNERAL",
        mode: "PERCENTAGE",
        basisPoints: 10000,
        priority: 1,
        receivesRemainder: true,
      },
    ],
  }),
  ...calculateSplit("TELEMEDICINE", telemedicineFirstCycle, {
    id: "telemedicine",
    version: 1,
    items: [
      {
        recipientCode: "MOBIMEDICAL",
        productCode: "TELEMEDICINE",
        mode: "PERCENTAGE",
        basisPoints: 7500,
        priority: 1,
        receivesRemainder: false,
      },
      {
        recipientCode: "LUTO_CRUZEIRO",
        productCode: "TELEMEDICINE",
        mode: "PERCENTAGE",
        basisPoints: 2500,
        priority: 2,
        receivesRemainder: true,
      },
    ],
  }),
];

const signature = new FakeSignatureProvider();
const paglog = new FakePaglogProvider();
const mobimedical = new FakeMobiMedicalProvider();
const eva = new FakeEvaConnector();

console.log("\n=== LUTO CRUZEIRO — DEMO E2E ===");
console.log(`Primeiro ciclo: ${formatBRL(quote.grandFirstCycleCents)}`);
console.log(`Recorrência: ${formatBRL(quote.recurringTotalCents)}`);

const envelope = await signature.createEnvelope({
  idempotencyKey: `signature:${contractId}`,
  contractId,
  documentName: "Termos Luto Cruzeiro + MobiMedical",
  signers: [
    {
      name: "Cliente Demo",
      email: "cliente@example.com",
      role: "CONTRACTING_PARTY",
      authentication: "EMAIL",
    },
  ],
});
await signature.sendEnvelope(envelope.externalId);
signature.sign(envelope.externalId);
console.log(`Contrato assinado: ${envelope.externalId}`);

const charge = await paglog.createCharge({
  idempotencyKey: `charge:${orderId}:first`,
  customerId: crypto.randomUUID(),
  amountCents: quote.grandFirstCycleCents,
  method: "PIX",
  dueDate: new Date(Date.now() + 86400000).toISOString().slice(0, 10),
  allocations,
  metadata: { orderId, correlationId },
});
paglog.markPaid(charge.externalId, true);
console.log(`Pagamento confirmado: ${charge.externalId}`);

const beneficiary = await mobimedical.provisionBeneficiary({
  idempotencyKey: `mobimedical:${orderId}:holder`,
  subscriptionId: crypto.randomUUID(),
  personId: crypto.randomUUID(),
  fullName: "Cliente Demo",
});
console.log(`Telemedicina ativa: ${beneficiary.externalId}`);

const commission = calculateCommission(
  {
    id: "commission-rule-demo",
    version: 1,
    productCode: "FUNERAL",
    mode: "FIXED",
    fixedAmountCents: 2_000n,
    basis: "FIRST_PAYMENT",
    validationDays: 0,
    reverseOnRefund: true,
    active: true,
  },
  {
    id: crypto.randomUUID(),
    sellerId: crypto.randomUUID(),
    orderItemId: crypto.randomUUID(),
    paymentId: crypto.randomUUID(),
    paidAmountCents: funeralFirstCycle,
    paidAt: new Date(),
  },
);
console.log(`Comissão elegível: ${formatBRL(commission.amountCents)}`);

await eva.publish(
  createEvent({
    eventId: crypto.randomUUID(),
    eventType: "billing.payment.confirmed.v1",
    organizationId,
    aggregateType: "order",
    aggregateId: orderId,
    correlationId,
    source: "PLATFORM",
    payload: {
      chargeExternalId: charge.externalId,
      status: "SETTLED",
    },
  }),
);

console.log(`Evento devolvido à EVA: ${eva.published[0]?.eventType}`);
console.log("=== DEMO CONCLUÍDA SEM EFEITOS REAIS ===\n");
