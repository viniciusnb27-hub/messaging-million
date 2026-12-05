import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import {
  calculateQuote,
  calculateSplit,
  createEvent,
  formatBRL,
  type BeneficiaryInput,
  type PricingComponent,
  type SplitAllocation,
} from "@yatta/domain";
import {
  FakeEvaConnector,
  FakeMobiMedicalProvider,
  FakePaglogProvider,
  FakeSignatureProvider,
} from "@yatta/integrations";

const port = Number(process.env.PORT ?? 8787);
const organizationId = "10000000-0000-4000-8000-000000000001";

const paglog = new FakePaglogProvider();
const signature = new FakeSignatureProvider();
const mobimedical = new FakeMobiMedicalProvider();
const eva = new FakeEvaConnector();

interface DemoFlow {
  id: string;
  orderId: string;
  contractId: string;
  householdId: string;
  envelopeId?: string;
  chargeId?: string;
  telemedicineIds: string[];
  status: "CREATED" | "AWAITING_SIGNATURE" | "AWAITING_PAYMENT" | "PAID" | "ACTIVE";
  events: Array<{ type: string; at: string; payload: Record<string, unknown> }>;
}

const flows = new Map<string, DemoFlow>();

const components: PricingComponent[] = [
  {
    id: "00000000-0000-4000-8000-000000000001",
    code: "FUNERAL_ADHESION",
    productCode: "FUNERAL",
    label: "Adesão funerária por vida",
    type: "INSTALLMENT_PER_PERSON",
    amountCents: 50_000n,
    installments: 10,
    appliesToRoles: ["PRIMARY_HOLDER", "DEPENDENT"],
    required: true,
    selectedByDefault: true,
    metadata: { demo: true },
  },
  {
    id: "00000000-0000-4000-8000-000000000002",
    code: "FUNERAL_MAINTENANCE",
    productCode: "FUNERAL",
    label: "Manutenção mensal",
    type: "RECURRING_PERCENTAGE_OF_BASE",
    basisPoints: 100,
    baseComponentCode: "FUNERAL_ADHESION",
    required: true,
    selectedByDefault: true,
    metadata: { demo: true },
  },
  {
    id: "00000000-0000-4000-8000-000000000003",
    code: "TELEMEDICINE_MONTHLY",
    productCode: "TELEMEDICINE",
    label: "Telemedicina por vida",
    type: "RECURRING_PER_PERSON",
    amountCents: 3_990n,
    appliesToRoles: ["TELEMEDICINE_BENEFICIARY"],
    required: true,
    selectedByDefault: true,
    metadata: { demo: true },
  },
];

function serialize(value: unknown): string {
  return JSON.stringify(value, (_key, item: unknown) =>
    typeof item === "bigint" ? item.toString() : item,
  );
}

function json(
  response: ServerResponse,
  status: number,
  body: unknown,
  requestId: string = crypto.randomUUID(),
): void {
  response.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "access-control-allow-origin": "*",
    "access-control-allow-headers": "content-type, x-request-id",
    "access-control-allow-methods": "GET, POST, OPTIONS",
    "x-request-id": requestId,
  });
  response.end(serialize(body));
}

async function readBody(request: IncomingMessage): Promise<Record<string, unknown>> {
  const chunks: Uint8Array[] = [];
  for await (const chunk of request) {
    chunks.push(Buffer.isBuffer(chunk) ? new Uint8Array(chunk) : Buffer.from(chunk));
  }
  if (chunks.length === 0) return {};
  return JSON.parse(Buffer.concat(chunks).toString("utf8")) as Record<string, unknown>;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

function stringValue(value: unknown, fallback: string): string {
  return typeof value === "string" ? value : fallback;
}

function offerValue(value: unknown): "FUNERAL_ONLY" | "TELEMEDICINE_ONLY" | "COMBO" {
  const offer = stringValue(value, "COMBO");
  return offer === "FUNERAL_ONLY" || offer === "TELEMEDICINE_ONLY" ? offer : "COMBO";
}

function dependentValue(value: unknown): { name: string; funeral: boolean; telemedicine: boolean } {
  const record = isRecord(value) ? value : {};
  return {
    name: stringValue(record.name, "Dependente"),
    funeral: record.funeral !== false,
    telemedicine: record.telemedicine !== false,
  };
}

function buildBeneficiaries(input: {
  holderName: string;
  dependents: Array<{
    name: string;
    funeral: boolean;
    telemedicine: boolean;
  }>;
  offer: "FUNERAL_ONLY" | "TELEMEDICINE_ONLY" | "COMBO";
}): BeneficiaryInput[] {
  const funeral = input.offer !== "TELEMEDICINE_ONLY";
  const telemedicine = input.offer !== "FUNERAL_ONLY";

  return [
    {
      personId: crypto.randomUUID(),
      roles: ["PRIMARY_HOLDER", ...(telemedicine ? (["TELEMEDICINE_BENEFICIARY"] as const) : [])],
      billable: true,
      funeralCovered: funeral,
      telemedicineCovered: telemedicine,
    },
    ...input.dependents.map((dependent) => ({
      personId: crypto.randomUUID(),
      roles: [
        "DEPENDENT" as const,
        ...(dependent.telemedicine ? (["TELEMEDICINE_BENEFICIARY"] as const) : []),
      ],
      billable: true,
      funeralCovered: funeral && dependent.funeral,
      telemedicineCovered: telemedicine && dependent.telemedicine,
    })),
  ];
}

function quoteFor(
  offer: "FUNERAL_ONLY" | "TELEMEDICINE_ONLY" | "COMBO",
  beneficiaries: BeneficiaryInput[],
) {
  const activeComponents = components.filter((component) =>
    offer === "FUNERAL_ONLY"
      ? component.productCode === "FUNERAL"
      : offer === "TELEMEDICINE_ONLY"
        ? component.productCode === "TELEMEDICINE"
        : true,
  );

  return calculateQuote(activeComponents, {
    beneficiaries,
    selectedComponentCodes: activeComponents.map((component) => component.code),
  });
}

function productFirstCycle(
  productCode: "FUNERAL" | "TELEMEDICINE",
  quote: ReturnType<typeof quoteFor>,
): bigint {
  return quote.lines
    .filter((line) => line.productCode === productCode)
    .reduce((sum, line) => {
      if (line.cadence === "INSTALLMENT") {
        return sum + line.totalAmountCents / BigInt(line.installments);
      }
      return sum + line.totalAmountCents;
    }, 0n);
}

function splitForQuote(
  offer: "FUNERAL_ONLY" | "TELEMEDICINE_ONLY" | "COMBO",
  quote: ReturnType<typeof quoteFor>,
): SplitAllocation[] {
  const allocations: SplitAllocation[] = [];

  if (offer !== "TELEMEDICINE_ONLY") {
    const total = productFirstCycle("FUNERAL", quote);
    allocations.push(
      ...calculateSplit("FUNERAL", total, {
        id: "funeral-demo",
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
    );
  }

  if (offer !== "FUNERAL_ONLY") {
    const total = productFirstCycle("TELEMEDICINE", quote);
    allocations.push(
      ...calculateSplit("TELEMEDICINE", total, {
        id: "telemedicine-demo",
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
    );
  }

  return allocations;
}

function appendEvent(flow: DemoFlow, type: string, payload: Record<string, unknown>): void {
  flow.events.push({ type, at: new Date().toISOString(), payload });
}

async function handleRequest(request: IncomingMessage, response: ServerResponse): Promise<void> {
  const requestId = request.headers["x-request-id"]?.toString() ?? crypto.randomUUID();
  const url = new URL(request.url ?? "/", `http://${request.headers.host ?? "localhost"}`);

  if (request.method === "OPTIONS") {
    json(response, 204, {}, requestId);
    return;
  }

  try {
    if (request.method === "GET" && url.pathname === "/health") {
      json(
        response,
        200,
        {
          status: "healthy",
          mode: "fake",
          providers: {
            paglog: paglog.providerName,
            signature: signature.providerName,
            mobimedical: mobimedical.providerName,
          },
          timestamp: new Date().toISOString(),
        },
        requestId,
      );
      return;
    }

    if (request.method === "POST" && url.pathname === "/api/mock/quote") {
      const body = await readBody(request);
      const offer = offerValue(body.offer);
      const holderName = stringValue(body.holderName, "Cliente Demo");
      const dependents = Array.isArray(body.dependents) ? body.dependents.map(dependentValue) : [];

      const beneficiaries = buildBeneficiaries({ holderName, dependents, offer });
      const quote = quoteFor(offer, beneficiaries);
      const allocations = splitForQuote(offer, quote);

      json(
        response,
        200,
        {
          quote,
          allocations,
          formatted: {
            firstCycle: formatBRL(quote.grandFirstCycleCents),
            recurring: formatBRL(quote.recurringTotalCents),
          },
          warning: "Valores sintéticos para desenvolvimento.",
        },
        requestId,
      );
      return;
    }

    if (request.method === "POST" && url.pathname === "/api/mock/flows") {
      const body = await readBody(request);
      const offer = offerValue(body.offer);
      const holderName = stringValue(body.holderName, "Cliente Demo");
      const email = stringValue(body.email, "cliente@example.com");
      const dependents = Array.isArray(body.dependents) ? body.dependents.map(dependentValue) : [];

      const beneficiaries = buildBeneficiaries({ holderName, dependents, offer });
      const quote = quoteFor(offer, beneficiaries);
      const allocations = splitForQuote(offer, quote);
      const id = crypto.randomUUID();
      const orderId = crypto.randomUUID();
      const contractId = crypto.randomUUID();

      const flow: DemoFlow = {
        id,
        orderId,
        contractId,
        householdId: crypto.randomUUID(),
        telemedicineIds: [],
        status: "CREATED",
        events: [],
      };

      appendEvent(flow, "sales.intent.received.v1", { source: "EVA_FAKE", offer });

      const envelope = await signature.createEnvelope({
        idempotencyKey: `signature:${contractId}`,
        contractId,
        documentName: `Contrato ${contractId}`,
        signers: [
          {
            name: holderName,
            email,
            role: "CONTRACTING_PARTY",
            authentication: "EMAIL",
          },
        ],
      });
      await signature.sendEnvelope(envelope.externalId);
      flow.envelopeId = envelope.externalId;
      flow.status = "AWAITING_SIGNATURE";
      appendEvent(flow, "contract.signature.requested.v1", {
        envelopeId: envelope.externalId,
      });

      const charge = await paglog.createCharge({
        idempotencyKey: `charge:first:${orderId}`,
        customerId: crypto.randomUUID(),
        amountCents: quote.grandFirstCycleCents,
        method: stringValue(body.method, "PIX") === "BOLETO" ? "BOLETO" : "PIX",
        dueDate: new Date(Date.now() + 5 * 86400000).toISOString().slice(0, 10),
        allocations,
        metadata: { orderId, contractId, flowId: id },
      });
      flow.chargeId = charge.externalId;

      flows.set(id, flow);

      json(
        response,
        201,
        {
          flow,
          quote,
          allocations,
          envelope,
          charge,
        },
        requestId,
      );
      return;
    }

    const signMatch = url.pathname.match(/^\/api\/mock\/flows\/([^/]+)\/sign$/);
    if (request.method === "POST" && signMatch) {
      const flow = flows.get(signMatch[1] ?? "");
      if (!flow || !flow.envelopeId) {
        json(response, 404, { error: { message: "Flow not found." } }, requestId);
        return;
      }

      const envelope = signature.sign(flow.envelopeId);
      flow.status = "AWAITING_PAYMENT";
      appendEvent(flow, "contract.signed.v1", { envelopeId: envelope.externalId });
      await eva.publish(
        createEvent({
          eventId: crypto.randomUUID(),
          eventType: "contract.signed.v1",
          organizationId,
          aggregateType: "contract",
          aggregateId: flow.contractId,
          correlationId: flow.id,
          source: "PLATFORM",
          payload: { envelopeId: envelope.externalId },
        }),
      );

      json(response, 200, { flow, envelope }, requestId);
      return;
    }

    const payMatch = url.pathname.match(/^\/api\/mock\/flows\/([^/]+)\/pay$/);
    if (request.method === "POST" && payMatch) {
      const flow = flows.get(payMatch[1] ?? "");
      if (!flow || !flow.chargeId) {
        json(response, 404, { error: { message: "Flow not found." } }, requestId);
        return;
      }

      if (flow.status !== "AWAITING_PAYMENT") {
        json(
          response,
          409,
          {
            error: { message: "Flow must be signed before payment." },
          },
          requestId,
        );
        return;
      }

      const charge = paglog.markPaid(flow.chargeId, true);
      flow.status = "PAID";
      appendEvent(flow, "billing.payment.confirmed.v1", {
        chargeId: charge.externalId,
        amountCents: charge.amountCents.toString(),
      });

      await eva.publish(
        createEvent({
          eventId: crypto.randomUUID(),
          eventType: "billing.payment.confirmed.v1",
          organizationId,
          aggregateType: "order",
          aggregateId: flow.orderId,
          correlationId: flow.id,
          source: "PLATFORM",
          payload: {
            chargeId: charge.externalId,
            amountCents: charge.amountCents.toString(),
          },
        }),
      );

      json(response, 200, { flow, charge }, requestId);
      return;
    }

    const activateMatch = url.pathname.match(/^\/api\/mock\/flows\/([^/]+)\/activate$/);
    if (request.method === "POST" && activateMatch) {
      const flow = flows.get(activateMatch[1] ?? "");
      if (!flow) {
        json(response, 404, { error: { message: "Flow not found." } }, requestId);
        return;
      }

      if (flow.status !== "PAID") {
        json(
          response,
          409,
          {
            error: { message: "Payment must be confirmed before activation." },
          },
          requestId,
        );
        return;
      }

      const body = await readBody(request);
      const people = Array.isArray(body.people)
        ? body.people.map((item) => {
            const value = isRecord(item) ? item : {};
            return {
              personId: stringValue(value.personId, crypto.randomUUID()),
              fullName: stringValue(value.fullName, "Beneficiário Demo"),
            };
          })
        : [{ personId: crypto.randomUUID(), fullName: "Cliente Demo" }];

      for (const person of people) {
        const enrollment = await mobimedical.provisionBeneficiary({
          idempotencyKey: `telemedicine:${flow.id}:${person.personId}`,
          subscriptionId: crypto.randomUUID(),
          personId: person.personId,
          fullName: person.fullName,
        });
        flow.telemedicineIds.push(enrollment.externalId);
      }

      flow.status = "ACTIVE";
      appendEvent(flow, "funeral.subscription.activated.v1", {});
      appendEvent(flow, "telemedicine.beneficiary.provisioned.v1", {
        count: flow.telemedicineIds.length,
      });
      appendEvent(flow, "commission.eligible.v1", { mode: "DEMO" });

      json(
        response,
        200,
        {
          flow,
          evaEvents: eva.published,
        },
        requestId,
      );
      return;
    }

    const flowMatch = url.pathname.match(/^\/api\/mock\/flows\/([^/]+)$/);
    if (request.method === "GET" && flowMatch) {
      const flow = flows.get(flowMatch[1] ?? "");
      if (!flow) {
        json(response, 404, { error: { message: "Flow not found." } }, requestId);
        return;
      }
      json(response, 200, { flow }, requestId);
      return;
    }

    json(response, 404, { error: { message: "Route not found." } }, requestId);
  } catch (error) {
    const message = error instanceof Error ? error.message : "Unexpected error.";
    json(response, 500, { error: { message, requestId } }, requestId);
  }
}

const server = createServer((request, response) => {
  void handleRequest(request, response);
});

server.listen(port, () => {
  console.log(`Luto Cruzeiro mock API running at http://localhost:${port}`);
});
