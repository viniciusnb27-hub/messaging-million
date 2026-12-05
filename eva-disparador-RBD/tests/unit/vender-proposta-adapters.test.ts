import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (name: string, args: unknown) => mocks.rpc(name, args) },
}));

import { genericProductAdapter, type GenericRpc } from "@/lib/eva/vender/adapters/generic";
import { mobimedicalAdapter } from "@/lib/eva/vender/adapters/mobimedical";
import { getAdapter, listSellableProducts } from "@/lib/eva/vender/product-adapter";
import type { CustomerDraft } from "@/lib/eva/vender/contract";

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const LEAD = "22222222-2222-4222-8222-222222222222";

const customer: CustomerDraft = {
  name: "Ana Souza",
  phone: "41999990000",
  document: "52998224725",
  companyLegalName: "",
  email: "",
  postalCode: "",
  city: "",
  state: "",
};

const quoteOf = (monthlyAmountCents: number, extra: Record<string, unknown> = {}) => ({
  lives: 1,
  monthlyAmountCents,
  unitAmountCents: monthlyAmountCents,
  extraPersonAmountCents: null,
  extraPersonMaxLives: null,
  ...extra,
});

const savedProposal = (extra: Record<string, unknown> = {}) => ({
  proposalId: "55555555-5555-4555-8555-555555555555",
  leadId: LEAD,
  customerKind: "PERSON",
  planCode: "INDIVIDUAL",
  lives: 1,
  unitAmountCents: 3990,
  monthlyAmountCents: 3990,
  billingMode: "PREPAID",
  status: "SENT",
  validUntil: "2026-11-16",
  ...extra,
});

beforeEach(() => mocks.rpc.mockReset());

function callsOf(name: string) {
  return mocks.rpc.mock.calls.filter(([called]) => called === name).map(([, args]) => args);
}

describe("adaptador MobiMedical (RPC mockada)", () => {
  it("Individual e Duplo: cotação do servidor sem vidas", async () => {
    mocks.rpc.mockResolvedValue({ data: quoteOf(3990), error: null });
    for (const planCode of ["INDIVIDUAL", "DUAL"]) {
      const result = await mobimedicalAdapter.quote({
        empresaId: EMPRESA,
        productCode: "MOBIMEDICAL",
        customerKind: "PERSON",
        planCode,
        lives: null,
      });
      expect(result.monthlyCents).toBe(3990);
    }
    const [first] = callsOf("eva_seller_proposal_quote");
    expect(first).toMatchObject({
      p_customer_kind: "PERSON",
      p_plan_code: "INDIVIDUAL",
      p_lives: null,
    });
  });

  it("Familiar: até 3 vidas usa o preço do plano; acima, manda as vidas", async () => {
    mocks.rpc.mockResolvedValue({ data: quoteOf(8990), error: null });
    const base = {
      empresaId: EMPRESA,
      productCode: "MOBIMEDICAL",
      customerKind: "PERSON",
      planCode: "FAMILY",
    } as const;
    await mobimedicalAdapter.quote({ ...base, lives: 3 });
    await mobimedicalAdapter.quote({ ...base, lives: 5 });
    const [three, five] = callsOf("eva_seller_proposal_quote");
    expect(three).toMatchObject({ p_plan_code: "FAMILY", p_lives: null });
    expect(five).toMatchObject({ p_plan_code: "FAMILY", p_lives: 5 });
  });

  it("Empresa por faixa: vidas e nota da faixa; pós-pago quando o PIX não vale", async () => {
    mocks.rpc.mockResolvedValue({
      data: quoteOf(120000, {
        lives: 12,
        prepaidAvailable: false,
        tier: { minLives: 10, maxLives: 20, unitAmountCents: 0, extraLifeAmountCents: 5000 },
      }),
      error: null,
    });
    const result = await mobimedicalAdapter.quote({
      empresaId: EMPRESA,
      productCode: "MOBIMEDICAL",
      customerKind: "COMPANY",
      planCode: "COMPANY_LIVES",
      lives: 12,
    });
    expect(callsOf("eva_seller_proposal_quote")[0]).toMatchObject({
      p_customer_kind: "COMPANY",
      p_plan_code: "COMPANY_LIVES",
      p_lives: 12,
    });
    expect(result.monthlyCents).toBe(120000);
    expect(result.prepaidAvailable).toBe(false);
    expect(result.note).toContain("por vida acima de 10");
    expect(result.note).toContain("fatura mensal");
  });

  it("salva Empresa em fatura mensal com CNPJ, razão social e CPF do responsável", async () => {
    mocks.rpc.mockResolvedValue({
      data: savedProposal({
        customerKind: "COMPANY",
        planCode: "COMPANY_LIVES",
        lives: 12,
        billingMode: "POSTPAID",
      }),
      error: null,
    });
    const view = await mobimedicalAdapter.saveProposal({
      empresaId: EMPRESA,
      leadId: LEAD,
      quote: {
        empresaId: EMPRESA,
        productCode: "MOBIMEDICAL",
        customerKind: "COMPANY",
        planCode: "COMPANY_LIVES",
        lives: 12,
      },
      customer: { ...customer, document: "11222333000181", companyLegalName: "Padaria LTDA" },
      send: false,
      billing: "INVOICE",
      holderCpf: "52998224725",
    } as never);
    const [call] = callsOf("eva_seller_proposal_save") as { p_input: Record<string, unknown> }[];
    expect(call.p_input).toMatchObject({
      customerKind: "COMPANY",
      planCode: "COMPANY_LIVES",
      billingMode: "POSTPAID",
      holderCpf: "52998224725",
      companyCnpj: "11222333000181",
      companyLegalName: "Padaria LTDA",
      lives: 12,
      send: false,
    });
    expect(view.billing).toBe("INVOICE");
    expect(view.planLabel).toBe("Empresa");
  });

  it("salva Pessoa Familiar com vidas e nunca manda preço", async () => {
    mocks.rpc.mockResolvedValue({
      data: savedProposal({ planCode: "FAMILY", lives: 5, monthlyAmountCents: 12000 }),
      error: null,
    });
    const view = await mobimedicalAdapter.saveProposal({
      empresaId: EMPRESA,
      leadId: LEAD,
      quote: {
        empresaId: EMPRESA,
        productCode: "MOBIMEDICAL",
        customerKind: "PERSON",
        planCode: "FAMILY",
        lives: 5,
      },
      customer,
      send: true,
    });
    const [call] = callsOf("eva_seller_proposal_save") as { p_input: Record<string, unknown> }[];
    expect(call.p_input).toMatchObject({
      planCode: "FAMILY",
      lives: 5,
      billingMode: "PREPAID",
      holderCpf: "52998224725",
    });
    expect(JSON.stringify(call.p_input)).not.toMatch(/amount|cents|price/i);
    expect(view.planLabel).toBe("Familiar");
    expect(view.nextStepText).toContain("Proposta enviada");
  });

  it("mensagem ao cliente continua falando da MobiMedical", () => {
    const text = mobimedicalAdapter.customerMessage({
      contactName: "Maria Souza",
      validUntil: null,
    });
    expect(text).toContain("Sua proposta da MobiMedical");
  });

  it("erro do servidor vira texto em português", async () => {
    mocks.rpc.mockResolvedValue({
      data: null,
      error: { message: "sales_proposal_company_lives_exceeded" },
    });
    await expect(
      mobimedicalAdapter.quote({
        empresaId: EMPRESA,
        productCode: "MOBIMEDICAL",
        customerKind: "COMPANY",
        planCode: "COMPANY_LIVES",
        lives: 9999,
      }),
    ).rejects.toThrow("Acima do máximo de vidas");
  });
});

describe("adaptador genérico (MobiPedidos e FreeMobi)", () => {
  const plansOk = {
    enabled: true,
    items: [
      {
        productCode: "MOBIPEDIDOS",
        planCode: "COMPLETO",
        label: "Completo",
        monthlyCents: 9990,
        billingInterval: "month",
        status: "approved",
        planId: "88888888-8888-4888-8888-888888888888",
      },
    ],
  };

  const makeRpc = (
    handlers: Record<string, unknown>,
  ): GenericRpc & { calls: [string, unknown][] } => {
    const calls: [string, unknown][] = [];
    const fn = (async (name: string, args?: unknown) => {
      calls.push([name, args]);
      const handler = handlers[name];
      if (handler instanceof Error) return { data: null, error: { message: handler.message } };
      return { data: handler ?? null, error: null };
    }) as GenericRpc & { calls: [string, unknown][] };
    fn.calls = calls;
    return fn;
  };

  it("bloqueia com 'venda desligada' quando a RPC ainda não existe", async () => {
    const adapter = genericProductAdapter(
      "MOBIPEDIDOS",
      makeRpc({ eva_product_plans_list: new Error("PGRST202") }),
    );
    const availability = await adapter.availability(EMPRESA);
    expect(availability).toMatchObject({ available: false, reason: "sales_disabled" });
    if (!availability.available) expect(availability.message).toContain("desligada");
    expect(await adapter.listPlans(EMPRESA)).toEqual([]);
  });

  it("bloqueia com 'sem plano cadastrado' quando não há plano aprovado", async () => {
    const adapter = genericProductAdapter(
      "FREEMOBI",
      makeRpc({ eva_product_plans_list: { enabled: true, items: [] } }),
    );
    const availability = await adapter.availability(EMPRESA);
    expect(availability).toMatchObject({ available: false, reason: "no_plan" });
    if (!availability.available) expect(availability.message).toContain("Sem plano cadastrado");
  });

  it("libera com plano aprovado e cota pelo valor do servidor", async () => {
    const adapter = genericProductAdapter(
      "MOBIPEDIDOS",
      makeRpc({ eva_product_plans_list: plansOk }),
    );
    expect(await adapter.availability(EMPRESA)).toEqual({ available: true });
    const quote = await adapter.quote({
      empresaId: EMPRESA,
      productCode: "MOBIPEDIDOS",
      customerKind: "COMPANY",
      planCode: "COMPLETO",
      lives: null,
    });
    expect(quote.monthlyCents).toBe(9990);
  });

  it("não vende quando o servidor devolve bloqueios", async () => {
    const adapter = genericProductAdapter(
      "MOBIPEDIDOS",
      makeRpc({
        eva_product_plans_list: plansOk,
        eva_product_sale_check: { saleBlockers: ["sales_disabled", "plan_not_approved"] },
      }),
    );
    await expect(
      adapter.saveProposal({
        empresaId: EMPRESA,
        leadId: LEAD,
        quote: {
          empresaId: EMPRESA,
          productCode: "MOBIPEDIDOS",
          customerKind: "COMPANY",
          planCode: "COMPLETO",
          lives: null,
        },
        customer,
        send: true,
      }),
    ).rejects.toThrow("Não dá para vender o MobiPedidos agora");
  });

  it("salva e envia; a lista só devolve a proposta do lead", async () => {
    const row = {
      id: "99999999-9999-4999-8999-999999999999",
      leadId: LEAD,
      planCode: "COMPLETO",
      quantity: 1,
      monthlyAmountCents: 9990,
      status: "DRAFT",
      validUntil: "2026-11-16",
    };
    const rpc = makeRpc({
      eva_product_plans_list: plansOk,
      eva_product_sale_check: { saleBlockers: [] },
      eva_product_proposal_save: row,
      eva_product_proposal_send: { ...row, status: "SENT" },
      eva_product_proposals_list: [
        row,
        { ...row, id: "x", leadId: "outro-lead" },
        { ...row, id: "y", leadId: null },
      ],
    });
    const adapter = genericProductAdapter("MOBIPEDIDOS", rpc);
    const view = await adapter.saveProposal({
      empresaId: EMPRESA,
      leadId: LEAD,
      quote: {
        empresaId: EMPRESA,
        productCode: "MOBIPEDIDOS",
        customerKind: "COMPANY",
        planCode: "COMPLETO",
        lives: null,
      },
      customer,
      send: true,
    });
    expect(view).toMatchObject({ status: "SENT", planLabel: "Completo", monthlyCents: 9990 });
    expect(rpc.calls.map(([name]) => name)).toContain("eva_product_proposal_send");
    const listed = await adapter.listProposals(EMPRESA, LEAD);
    expect(listed.map((item) => item.proposalId)).toEqual([row.id]);
    expect(adapter.customerMessage({ contactName: "Ana Souza", validUntil: null })).toContain(
      "Sua proposta do MobiPedidos",
    );
  });
});

describe("ponto de entrada", () => {
  it("getAdapter devolve o adaptador do produto", () => {
    expect(getAdapter("MOBIMEDICAL").code).toBe("MOBIMEDICAL");
    expect(getAdapter("FREEMOBI").label).toBe("FreeMobi");
  });

  it("listSellableProducts mostra o motivo do produto desligado, sem lançar", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: { message: "function not found" } });
    const list = await listSellableProducts(EMPRESA);
    expect(list.map((item) => item.code)).toEqual(["MOBIMEDICAL", "MOBIPEDIDOS", "FREEMOBI"]);
    expect(list[0]?.availability.available).toBe(true);
    expect(list[1]?.availability.available).toBe(false);
  });
});
