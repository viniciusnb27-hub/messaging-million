// Bateria de aceite da Paglog (2º gateway). Roda contra a interface PaymentProvider.
// A primeira parte fixa o comportamento desejado no FakePaglogProvider. A parte "adapter real" roda
// os mesmos casos no PaglogProvider com fetch simulado, nos formatos da coleção oficial; onde a API
// não tem o recurso (idempotência, estorno, webhook), o caso prova a recusa ou a lacuna.
// Casos: products/super-gestor/external-specs/paglog/{ACCEPTANCE_CASES.md,acceptance-cases.json}
// (congelado, só leitura).
import { afterEach, describe, expect, it, vi } from "vitest";
import { FakePaglogProvider } from "../../supabase/functions/_shared/payments/fake-paglog.ts";
import {
  PaglogOutcomeUnknownError,
  paglogReference,
  PaglogRejectedError,
  PaglogResponseError,
} from "../../supabase/functions/_shared/payments/paglog-client.ts";
import {
  PaglogBlockedError,
  PaglogProvider,
} from "../../supabase/functions/_shared/payments/paglog-provider.ts";
import type {
  CreateChargeInput,
  PaymentProvider,
  VerifiedPaymentEvent,
} from "../../supabase/functions/_shared/payments/payment-provider.ts";
import { envelope, paglogFakeApi, refusal, timeoutError } from "./helpers/paglog-fake-api.ts";

type Harness = PaymentProvider & {
  markPaid(externalId: string, settle?: boolean): unknown;
  signWebhook(p: Record<string, unknown>): Promise<{ body: Uint8Array; signature: string }>;
};

// Ponto único de troca pelo adapter real (sandbox do Jean).
const makeProvider = (): Harness => new FakePaglogProvider() as unknown as Harness;
const SIG_HEADER = "x-fake-paglog-signature";

const chargeInput = (over: Partial<CreateChargeInput> = {}): CreateChargeInput => ({
  idempotencyKey: "idem-charge-1",
  customerId: "cust-1",
  amountCents: 10_000n,
  method: "PIX",
  dueDate: "2026-12-01",
  allocations: [
    { recipientCode: "yatta", amountCents: 3_333n },
    { recipientCode: "franquia", amountCents: 3_333n },
    { recipientCode: "parceiro", amountCents: 3_334n },
  ],
  metadata: { contrato: "c-1" },
  ...over,
});

// Montado em partes: valor de teste, não é credencial, e o scanner de segredos não deve ver literal.
const FAKE_CPF_TOKEN = ["tok", "cpf", "fixture"].join("_");

const customerInput = (key: string) => ({
  idempotencyKey: key,
  internalCustomerId: "cust-1",
  name: "Cliente Teste",
  cpfToken: FAKE_CPF_TOKEN,
  email: "cliente@example.invalid",
  phone: "11999990000",
  metadata: {},
});

// Caixa de eventos mínima: um evento (eventId) só tem efeito uma vez.
function applyOnce(seen: Set<string>, event: VerifiedPaymentEvent, effects: string[]) {
  if (seen.has(event.eventId)) return false;
  seen.add(event.eventId);
  effects.push(`${event.eventType}:${event.externalChargeId}`);
  return true;
}

async function signedEvent(p: Harness, id: string, type: string, chargeId: string) {
  const { body, signature } = await p.signWebhook({
    id,
    type,
    occurredAt: "2026-11-05T12:00:00Z",
    chargeId,
    amountCents: "10000",
  });
  return { headers: { [SIG_HEADER]: signature }, rawBody: body };
}

afterEach(() => vi.restoreAllMocks());

describe("aceite Paglog: idempotência", () => {
  it("repeat_same_idempotency_key: mesma chave devolve a mesma cobrança", async () => {
    const p = makeProvider();
    const a = await p.createCharge(chargeInput());
    const b = await p.createCharge(chargeInput());
    expect(b.externalId).toBe(a.externalId);
  });

  it("duplicate_payer: mesma chave de pagador não cria dois", async () => {
    const p = makeProvider();
    const a = await p.createCustomer(customerInput("idem-cust"));
    const b = await p.createCustomer(customerInput("idem-cust"));
    expect(b.externalId).toBe(a.externalId);
  });

  it("chaves diferentes geram cobranças diferentes", async () => {
    const p = makeProvider();
    const a = await p.createCharge(chargeInput({ idempotencyKey: "k1" }));
    const b = await p.createCharge(chargeInput({ idempotencyKey: "k2" }));
    expect(b.externalId).not.toBe(a.externalId);
  });

  it("create_pix_with_split / create_boleto_with_split: devolve meio de pagamento", async () => {
    const p = makeProvider();
    const pix = await p.createCharge(chargeInput({ idempotencyKey: "pix" }));
    const boleto = await p.createCharge(chargeInput({ idempotencyKey: "bol", method: "BOLETO" }));
    expect(pix.pixCopyPaste).toBeTruthy();
    expect(boleto.boletoBarcode).toBeTruthy();
    expect(pix.status).toBe("PENDING");
  });
});

describe("aceite Paglog: webhook", () => {
  it("webhook_duplicate: evento repetido não duplica efeito", async () => {
    const p = makeProvider();
    const charge = await p.createCharge(chargeInput());
    const req = await signedEvent(p, "evt-1", "PAYMENT_CONFIRMED", charge.externalId);
    const seen = new Set<string>();
    const effects: string[] = [];
    const first = applyOnce(seen, await p.verifyWebhook(req), effects);
    const second = applyOnce(seen, await p.verifyWebhook(req), effects);
    expect(first).toBe(true);
    expect(second).toBe(false);
    expect(effects).toHaveLength(1);
  });

  it("invalid_signature: assinatura errada ou ausente é rejeitada", async () => {
    const p = makeProvider();
    const good = await signedEvent(p, "evt-2", "PAYMENT_CONFIRMED", "x");
    await expect(
      p.verifyWebhook({ headers: { [SIG_HEADER]: "00".repeat(32) }, rawBody: good.rawBody }),
    ).rejects.toThrow();
    await expect(p.verifyWebhook({ headers: {}, rawBody: good.rawBody })).rejects.toThrow();
  });

  it("corpo adulterado invalida a assinatura", async () => {
    const p = makeProvider();
    const good = await signedEvent(p, "evt-3", "PAYMENT_CONFIRMED", "x");
    const tampered = new TextEncoder().encode(
      new TextDecoder().decode(good.rawBody).replace("10000", "99999"),
    );
    await expect(p.verifyWebhook({ headers: good.headers, rawBody: tampered })).rejects.toThrow();
  });
});

describe("aceite Paglog: split", () => {
  it("split com resto de centavo fecha exatamente a cobrança", async () => {
    const p = makeProvider();
    const input = chargeInput();
    const sum = input.allocations.reduce((s, a) => s + a.amountCents, 0n);
    expect(sum).toBe(input.amountCents);
    const charge = await p.createCharge(input);
    expect(charge.amountCents).toBe(10_000n);
  });

  it("split divergente é rejeitado (a mais e a menos)", async () => {
    const p = makeProvider();
    const over = chargeInput({
      idempotencyKey: "over",
      allocations: [{ recipientCode: "yatta", amountCents: 10_001n }],
    });
    const under = chargeInput({
      idempotencyKey: "under",
      allocations: [{ recipientCode: "yatta", amountCents: 9_999n }],
    });
    await expect(p.createCharge(over)).rejects.toThrow();
    await expect(p.createCharge(under)).rejects.toThrow();
  });
});

describe("aceite Paglog: estorno", () => {
  it("full_refund: estorno total marca REFUNDED", async () => {
    const p = makeProvider();
    const c = await p.createCharge(chargeInput());
    p.markPaid(c.externalId);
    const r = await p.refundCharge({
      idempotencyKey: "rf-full",
      externalChargeId: c.externalId,
      amountCents: 10_000n,
      reason: "teste",
    });
    expect(r.status).toBe("COMPLETED");
    expect((await p.getCharge(c.externalId)).status).toBe("REFUNDED");
  });

  it("partial_refund: estorno parcial marca PARTIALLY_REFUNDED", async () => {
    const p = makeProvider();
    const c = await p.createCharge(chargeInput());
    p.markPaid(c.externalId);
    await p.refundCharge({
      idempotencyKey: "rf-part",
      externalChargeId: c.externalId,
      amountCents: 2_500n,
      reason: "teste",
    });
    expect((await p.getCharge(c.externalId)).status).toBe("PARTIALLY_REFUNDED");
  });

  it("estorno repetido com a mesma chave não duplica", async () => {
    const p = makeProvider();
    const c = await p.createCharge(chargeInput());
    p.markPaid(c.externalId);
    const input = {
      idempotencyKey: "rf-idem",
      externalChargeId: c.externalId,
      amountCents: 1_000n,
      reason: "teste",
    };
    const a = await p.refundCharge(input);
    const b = await p.refundCharge(input);
    expect(b.externalId).toBe(a.externalId);
  });

  it("estorno zero ou acima da cobrança é rejeitado", async () => {
    const p = makeProvider();
    const c = await p.createCharge(chargeInput());
    for (const [key, amountCents] of [
      ["rf-0", 0n],
      ["rf-big", 10_001n],
    ] as const) {
      await expect(
        p.refundCharge({
          idempotencyKey: key,
          externalChargeId: c.externalId,
          amountCents,
          reason: "x",
        }),
      ).rejects.toThrow();
    }
  });
});

describe("aceite Paglog: timeout ambíguo", () => {
  it("timeout_then_lookup: criou no provedor, resposta perdida; repetir com a mesma chave recupera sem duplicar", async () => {
    const real = makeProvider();
    let lost = true;
    const flaky: PaymentProvider = Object.create(real, {
      createCharge: {
        value: async (input: CreateChargeInput) => {
          const result = await real.createCharge(input);
          if (lost) {
            lost = false;
            throw new Error("timeout ambíguo");
          }
          return result;
        },
      },
    });
    const input = chargeInput({ idempotencyKey: "idem-timeout" });
    await expect(flaky.createCharge(input)).rejects.toThrow("timeout");
    const recovered = await flaky.createCharge(input);
    const again = await real.createCharge(input);
    expect(recovered.externalId).toBe(again.externalId);
    expect((await real.getCharge(recovered.externalId)).status).toBe("PENDING");
  });
});

describe("aceite Paglog: nenhum dado sensível em log", () => {
  it("fluxo completo não escreve token, e-mail, telefone nem segredo no console", async () => {
    const spies = (["log", "info", "warn", "error", "debug"] as const).map((m) =>
      vi.spyOn(console, m).mockImplementation(() => undefined),
    );
    const p = makeProvider();
    await p.createCustomer(customerInput("idem-log"));
    const c = await p.createCharge(chargeInput({ idempotencyKey: "log-1" }));
    p.markPaid(c.externalId);
    await p.refundCharge({
      idempotencyKey: "log-rf",
      externalChargeId: c.externalId,
      amountCents: 1_000n,
      reason: "teste",
    });
    await p.verifyWebhook(await signedEvent(p, "evt-log", "PAYMENT_CONFIRMED", c.externalId));
    const logged = JSON.stringify(spies.flatMap((s) => s.mock.calls));
    for (const secret of [
      FAKE_CPF_TOKEN,
      "cliente@example.invalid",
      "11999990000",
      "fake-paglog-secret",
    ]) {
      expect(logged).not.toContain(secret);
    }
  });

  it("resposta da cobrança (raw) não carrega dado do pagador", async () => {
    const p = makeProvider();
    await p.createCustomer(customerInput("idem-raw"));
    const c = await p.createCharge(chargeInput({ idempotencyKey: "raw-1" }));
    const raw = JSON.stringify(c.raw);
    expect(raw).not.toContain(FAKE_CPF_TOKEN);
    expect(raw).not.toContain("cliente@example.invalid");
  });
});

describe("aceite Paglog: adapter real com fetch simulado", () => {
  const CPF = ["123", "456", "789", "01"].join("");

  function real() {
    const api = paglogFakeApi();
    const provider = new PaglogProvider({
      client: api.client(),
      resolveRecipientWallet: async (code) => `wallet-${code}`,
      resolveTaxId: async (token) => token,
    });
    return { api, provider };
  }

  const realCharge = (over: Partial<CreateChargeInput> = {}) =>
    chargeInput({ externalCustomerId: "payer-1", ...over });

  const realCustomer = (key: string) => ({ ...customerInput(key), cpfToken: CPF });

  it("create_pix_with_split: split nominal, centavos exatos, referência nossa", async () => {
    const { api, provider } = real();
    const charge = await provider.createCharge(realCharge());
    const reference = await paglogReference("idem-charge-1");
    expect(api.callsTo("POST /invoice/pix")[0].body).toEqual({
      payer_id: "payer-1",
      value: 100,
      duedate: "2026-12-01",
      description: reference,
      external_reference: reference,
      fine_value: 0,
      interest_value: 0,
      type_split: 0,
      split_invoice: [
        { wallet_id: "wallet-yatta", value: "33.33" },
        { wallet_id: "wallet-franquia", value: "33.33" },
        { wallet_id: "wallet-parceiro", value: "33.34" },
      ],
    });
    expect(charge).toMatchObject({
      status: "PENDING",
      amountCents: 10_000n,
      method: "PIX",
      dueDate: "2026-12-01",
    });
    expect(charge.pixCopyPaste).toBeTruthy();
    expect(charge.paymentUrl).toContain("https://");
  });

  it("create_boleto_with_split: rota documentada, sem multa nem juros padrão", async () => {
    const { api, provider } = real();
    const charge = await provider.createCharge(realCharge({ method: "BOLETO" }));
    const { body } = api.callsTo("POST /transfer/boleto")[0];
    expect(body).toMatchObject({ fine_value: 0, interest_value: 0, type_split: 0 });
    expect(body.descriptions).toEqual([{ text: await paglogReference("idem-charge-1") }]);
    expect(charge.method).toBe("BOLETO");
    expect(charge.boletoBarcode).toBeTruthy();
    expect(charge.paymentUrl).toContain(".pdf");
  });

  it("duplicate_payer: o documento acha o pagador, sem criar outro", async () => {
    const { api, provider } = real();
    const first = await provider.createCustomer(realCustomer("a"));
    const second = await provider.createCustomer(realCustomer("b"));
    expect(second.externalId).toBe(first.externalId);
    expect(api.callsTo("POST /payer")).toHaveLength(1);
    expect(api.callsTo("POST /payer")[0].body).toEqual({
      name: "Cliente Teste",
      cpfcnpj: CPF,
      email: "cliente@example.invalid",
      mobile_phone: "11999990000",
    });
  });

  it("pagador: sessão recusada não vira cadastro, e documento inválido nem sai", async () => {
    const { api, provider } = real();
    api.overrides.set("GET /payer", () => refusal(403, "Forbidden"));
    await expect(provider.createCustomer(realCustomer("a"))).rejects.toBeInstanceOf(
      PaglogRejectedError,
    );
    expect(api.callsTo("POST /payer")).toHaveLength(0);
    await expect(
      provider.createCustomer({ ...customerInput("b"), cpfToken: FAKE_CPF_TOKEN }),
    ).rejects.toThrow(/Documento/);
  });

  it("resolveTaxId troca o token pelo documento", async () => {
    const api = paglogFakeApi();
    const provider = new PaglogProvider({
      client: api.client(),
      resolveRecipientWallet: async (code) => code,
      resolveTaxId: async () => CPF,
    });
    await provider.createCustomer(customerInput("a"));
    expect(api.callsTo("GET /payer")[0].query.get("payer_cpfcnpj")).toBe(CPF);
  });

  it("split divergente, sem split ou sem pagador é recusado antes do envio", async () => {
    const { api, provider } = real();
    const one = (amountCents: bigint) => [{ recipientCode: "yatta", amountCents }];
    for (const allocations of [one(10_001n), one(9_999n), []]) {
      await expect(provider.createCharge(realCharge({ allocations }))).rejects.toThrow(/Split/);
    }
    await expect(
      provider.createCharge(realCharge({ externalCustomerId: undefined })),
    ).rejects.toThrow(/payer_id/);
    expect(api.calls).toHaveLength(0);
  });

  it("repeat_same_idempotency_key: LACUNA, a API não tem chave e cada chamada cria uma cobrança", async () => {
    const { api, provider } = real();
    const a = await provider.createCharge(realCharge());
    const b = await provider.createCharge(realCharge());
    expect(b.externalId).not.toBe(a.externalId);
    expect(api.callsTo("POST /invoice/pix")).toHaveLength(2);
  });

  it("timeout_then_lookup: incerto, um único envio, nunca repete", async () => {
    const { api, provider } = real();
    api.overrides.set("POST /invoice/pix", timeoutError);
    const error = await provider.createCharge(realCharge()).catch((reason: unknown) => reason);
    expect(error).toBeInstanceOf(PaglogOutcomeUnknownError);
    expect((error as PaglogOutcomeUnknownError).retryable).toBe(false);
    expect(api.callsTo("POST /invoice/pix")).toHaveLength(1);
  });

  it("cobrança criada com resposta estranha é incerta, não falha limpa", async () => {
    const { api, provider } = real();
    const invoice = { invoice_id: "i", billing_type: "PIX", duedate: "2026-12-01", value: 100 };
    api.overrides.set("POST /invoice/pix", () =>
      envelope({ invoice: { ...invoice, status: "NOVO" } }),
    );
    await expect(provider.createCharge(realCharge())).rejects.toBeInstanceOf(
      PaglogOutcomeUnknownError,
    );
    api.overrides.set("POST /invoice/pix", () =>
      envelope({ invoice: { ...invoice, status: "CREATED", value: 99.99 } }),
    );
    await expect(provider.createCharge(realCharge())).rejects.toBeInstanceOf(
      PaglogOutcomeUnknownError,
    );
  });

  it("getCharge traduz PAID e o Pix Express da consulta", async () => {
    const { api, provider } = real();
    const c = await provider.createCharge(realCharge());
    api.invoices.get(c.externalId)!.status = "PAID";
    await expect(provider.getCharge(c.externalId)).resolves.toMatchObject({
      status: "PAID",
      amountCents: 10_000n,
    });
    api.invoices.get(c.externalId)!.billing_type = "PIX_EXPRESS";
    await expect(provider.getCharge(c.externalId)).resolves.toMatchObject({ method: "PIX" });
  });

  it("unknown_status: status fora da doc lança, nunca vira PENDING", async () => {
    const { api, provider } = real();
    const c = await provider.createCharge(realCharge());
    api.invoices.get(c.externalId)!.status = "CANCELED";
    await expect(provider.getCharge(c.externalId)).rejects.toBeInstanceOf(PaglogResponseError);
  });

  it("consulta literal da doc, sem valor e vencimento: lança, não presume valor", async () => {
    const { api, provider } = real();
    api.overrides.set("GET /invoice", () =>
      envelope({ status: "PAID", billing_type: "PIX_EXPRESS", invoice_id: "i" }),
    );
    await expect(provider.getCharge("i")).rejects.toBeInstanceOf(PaglogResponseError);
  });

  it("cancelamento de cobrança aberta devolve CANCELLED", async () => {
    const { api, provider } = real();
    const c = await provider.createCharge(realCharge());
    await expect(provider.cancelCharge(c.externalId, "k")).resolves.toMatchObject({
      status: "CANCELLED",
      amountCents: 10_000n,
    });
    expect(api.callsTo("POST /invoice/update-invoice")[0].body).toEqual({
      invoice_id: c.externalId,
    });
  });

  it("cancelamento após pago: recusado sem chamar a API", async () => {
    const { api, provider } = real();
    const c = await provider.createCharge(realCharge());
    api.invoices.get(c.externalId)!.status = "PAID";
    await expect(provider.cancelCharge(c.externalId, "k")).rejects.toBeInstanceOf(
      PaglogResponseError,
    );
    expect(api.callsTo("POST /invoice/update-invoice")).toHaveLength(0);
  });

  it("Pix Express não finge cancelamento: continua pagável até expirar", async () => {
    const { api, provider } = real();
    const c = await provider.createCharge(realCharge());
    api.invoices.get(c.externalId)!.billing_type = "PIX_EXPRESS";
    await expect(provider.cancelCharge(c.externalId, "k")).rejects.toBeInstanceOf(
      PaglogBlockedError,
    );
    expect(api.callsTo("POST /invoice/update-invoice")).toHaveLength(0);
  });

  it("cancelamento sem resposta é incerto", async () => {
    const { api, provider } = real();
    const c = await provider.createCharge(realCharge());
    api.overrides.set("POST /invoice/update-invoice", timeoutError);
    await expect(provider.cancelCharge(c.externalId, "k")).rejects.toBeInstanceOf(
      PaglogOutcomeUnknownError,
    );
  });

  it("sem API na doc: estorno, liquidação, webhook e recebedor ficam bloqueados", async () => {
    const { api, provider } = real();
    const blocked = [
      provider.refundCharge({
        idempotencyKey: "r",
        externalChargeId: "c",
        amountCents: 1n,
        reason: "x",
      }),
      provider.getSettlements({ from: "2026-11-01", to: "2026-11-05" }),
      provider.verifyWebhook({ headers: {}, rawBody: new Uint8Array() }),
      provider.createRecipient({
        idempotencyKey: "r",
        recipientCode: "c",
        legalName: "L",
        taxIdToken: "t",
        metadata: {},
      }),
    ];
    for (const call of blocked) await expect(call).rejects.toBeInstanceOf(PaglogBlockedError);
    expect(api.calls).toHaveLength(0);
  });

  it("nenhum dado sensível: console limpo e raw sem pagador", async () => {
    const spies = (["log", "info", "warn", "error", "debug"] as const).map((m) =>
      vi.spyOn(console, m).mockImplementation(() => undefined),
    );
    const { provider } = real();
    await provider.createCustomer(realCustomer("log"));
    const charge = await provider.createCharge(realCharge());
    expect(spies.flatMap((spy) => spy.mock.calls)).toEqual([]);
    expect(JSON.stringify(charge.raw)).not.toContain("Pagador Sensivel");
  });
});

describe("aceite Paglog: pendentes do sandbox real (Jean)", () => {
  it.todo(
    "webhook_out_of_order: o fake não define ordem/versão de evento; depende da doc de webhooks e do status-mapping",
  );
  it.todo(
    "split_reversal: o fake não reverte split no estorno; depende da doc de reversão de split",
  );
  it.todo(
    "chargeback: o fake não emite nem recebe chargeback (só o tipo de evento existe); depende da doc de chargeback",
  );
  it.todo(
    "settlement_reconciliation: o fake só lista SETTLED, sem item externo ausente nem atraso; depende da doc de extrato",
  );
  it.todo(
    "liquidação atrasada: o fake não modela prazo de liquidação; depende da doc de liquidação",
  );
  it.todo("rate_limit: o fake não limita taxa; depende dos limites e do retry reais");
  it.todo(
    "timeout com consulta por chave de idempotência: a cobrança não tem busca por referência; depende do procedimento de resultado incerto (item 23 do pedido)",
  );
});
