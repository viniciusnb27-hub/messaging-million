import { describe, expect, it } from "vitest";
import {
  AUDIT_ORIGINS_DEFAULT,
  firstContactResultSchema,
  saleOriginNeedsAudit,
  COCKPIT_TABS,
  FIELD_SELLER_CODE_PATTERN,
  OPEN_LEADS_MAX,
  VENDER_PRODUCT_CODES,
  VENDER_PRODUCT_LABEL,
  VENDER_ROUTES,
  fieldMissionTodaySchema,
  fieldSalesTodaySchema,
  fieldWhatsappHref,
  fieldWhatsappText,
  firstContactPreview,
  firstContactPreviewNoLink,
  postsaleQueueSchema,
  productPlansListSchema,
  venderLeadHref,
} from "@/lib/eva/vender/contract";
import {
  MOCK_FIELD_SALES,
  MOCK_FIELD_TODAY,
  MOCK_LEAD_ID,
  MOCK_LEAD_CARDS,
  MOCK_OPEN_PINS,
  MOCK_PLANS,
  MOCK_POSTSALE,
  MOCK_PROPOSAL_SENT,
} from "@/components/eva/vender/mock";

describe("rotas do modo vendedor", () => {
  it("expõe as rotas fixas sob /vender", () => {
    expect(VENDER_ROUTES.home).toBe("/vender");
    expect(VENDER_ROUTES.sales).toBe("/vender/vendas");
    expect(VENDER_ROUTES.customers).toBe("/vender/clientes");
    expect(VENDER_ROUTES.field).toBe("/vender/campo");
  });

  it("monta a rota do lead com o id codificado", () => {
    expect(VENDER_ROUTES.lead(MOCK_LEAD_ID)).toBe(`/vender/${MOCK_LEAD_ID}`);
    expect(VENDER_ROUTES.lead("a/b c")).toBe("/vender/a%2Fb%20c");
  });

  it("abre o cockpit na aba pedida e usa Conversa por padrão", () => {
    expect(venderLeadHref(MOCK_LEAD_ID)).toBe(`/vender/${MOCK_LEAD_ID}?aba=conversa`);
    for (const aba of COCKPIT_TABS)
      expect(venderLeadHref(MOCK_LEAD_ID, aba)).toBe(`/vender/${MOCK_LEAD_ID}?aba=${aba}`);
  });

  it("as rotas fixas são distintas e ficam sob /vender/", () => {
    const fixas = [VENDER_ROUTES.sales, VENDER_ROUTES.customers, VENDER_ROUTES.field];
    expect(new Set(fixas).size).toBe(fixas.length);
    for (const rota of fixas) expect(rota.startsWith(`${VENDER_ROUTES.home}/`)).toBe(true);
  });
});

describe("código do vendedor no QR (campo)", () => {
  it("aceita seis caracteres maiúsculos ou dígitos entre colchetes", () => {
    expect(FIELD_SELLER_CODE_PATTERN.exec("Quero contratar. [v:ABC123]")?.[1]).toBe("ABC123");
    expect(FIELD_SELLER_CODE_PATTERN.exec("[v:A1B2C3] oi")?.[1]).toBe("A1B2C3");
  });

  it("recusa código curto, longo, minúsculo ou sem colchetes", () => {
    for (const texto of ["[v:ABC12]", "[v:abc123]", "v:ABC123", "[v:ABC-23]", "[v:]", ""])
      expect(FIELD_SELLER_CODE_PATTERN.test(texto)).toBe(false);
    expect(FIELD_SELLER_CODE_PATTERN.test("[v:ABC1234]")).toBe(false);
  });

  it("o texto do QR carrega o produto e o código, e o código é lido de volta", () => {
    const texto = fieldWhatsappText("MobiMedical", "ZX90QP");
    expect(texto).toBe("Quero contratar o MobiMedical. [v:ZX90QP]");
    expect(FIELD_SELLER_CODE_PATTERN.exec(texto)?.[1]).toBe("ZX90QP");
  });

  it("fieldWhatsappHref gera link wa.me com o texto codificado", () => {
    const href = fieldWhatsappHref("5541999990000", "MobiPedidos", "ABC123");
    expect(href.startsWith("https://wa.me/5541999990000?text=")).toBe(true);
    const url = new URL(href);
    expect(url.searchParams.get("text")).toBe("Quero contratar o MobiPedidos. [v:ABC123]");
    expect(href).not.toContain(" ");
    expect(href).not.toContain("[");
  });
});

describe("produtos", () => {
  it("todo código de produto tem rótulo em português", () => {
    for (const code of VENDER_PRODUCT_CODES)
      expect(VENDER_PRODUCT_LABEL[code].length).toBeGreaterThan(0);
    expect(VENDER_PRODUCT_LABEL.MOBIMEDICAL).toBe("MobiMedical");
  });

  it("os mocks só usam produtos conhecidos", () => {
    const conhecidos = new Set<string>(VENDER_PRODUCT_CODES);
    for (const plano of MOCK_PLANS) expect(conhecidos.has(plano.productCode)).toBe(true);
    for (const card of MOCK_LEAD_CARDS)
      if (card.productCode) expect(conhecidos.has(card.productCode)).toBe(true);
    for (const pin of MOCK_OPEN_PINS)
      if (pin.productCode) expect(conhecidos.has(pin.productCode)).toBe(true);
  });

  it("não passa do limite de atendimentos abertos nos mocks", () => {
    expect(MOCK_OPEN_PINS.length).toBeLessThanOrEqual(OPEN_LEADS_MAX);
  });
});

describe("schemas Zod contra os mocks", () => {
  it("fila de pós-venda", () => {
    expect(postsaleQueueSchema.safeParse({ enabled: true, items: MOCK_POSTSALE }).success).toBe(
      true,
    );
  });

  it("missão e visitas de hoje", () => {
    expect(fieldMissionTodaySchema.safeParse(MOCK_FIELD_TODAY).success).toBe(true);
    expect(
      fieldMissionTodaySchema.safeParse({ enabled: false, mission: null, visits: [] }).success,
    ).toBe(true);
  });

  it("vendas de hoje do campo", () => {
    expect(fieldSalesTodaySchema.safeParse(MOCK_FIELD_SALES).success).toBe(true);
  });

  it("planos do servidor, a partir dos planos de exemplo", () => {
    const linhas = MOCK_PLANS.map((plano) => ({
      productCode: plano.productCode,
      planCode: plano.planCode,
      label: plano.label,
      monthlyCents: plano.referenceMonthlyCents ?? 0,
      billingInterval: "MONTH",
      status: "ACTIVE",
    }));
    expect(productPlansListSchema.safeParse({ enabled: true, items: linhas }).success).toBe(true);
  });

  it("recusa motivo de pós-venda desconhecido e valor negativo", () => {
    const ruim = [{ ...MOCK_POSTSALE[0], reason: "qualquer_coisa" }];
    expect(postsaleQueueSchema.safeParse({ enabled: true, items: ruim }).success).toBe(false);
    const negativo = {
      ...MOCK_FIELD_SALES,
      items: [{ ...MOCK_FIELD_SALES.items[0], monthlyCents: -1 }],
    };
    expect(fieldSalesTodaySchema.safeParse(negativo).success).toBe(false);
  });

  it("a proposta enviada de exemplo diz que o cliente aceita e paga no portal", () => {
    // Regra do dono: o vendedor envia a PROPOSTA; o cliente aceita e paga no portal.
    expect(MOCK_PROPOSAL_SENT.status).toBe("SENT");
    expect(MOCK_PROPOSAL_SENT.nextStepText).toMatch(/aceita e paga pelo portal/);
    expect(MOCK_PROPOSAL_SENT.nextStepText).not.toMatch(/link de pagamento/i);
  });
});

describe("confirmação da venda com e sem link (V1.1)", () => {
  const input = {
    firstName: "Davi",
    sellerName: "Ana",
    productLabel: "MobiPedidos",
    planLabel: "Completo",
    monthlyLabel: "R$ 79,90",
  };

  it("a versão sem link pede SIM e não manda tocar em link", () => {
    const text = firstContactPreviewNoLink(input);
    expect(text).toContain("o plano Completo, por R$ 79,90 por mês");
    expect(text).toContain("Responda SIM para confirmar ou NÃO RECONHEÇO");
    expect(text).toContain("responda SAIR");
    expect(text).not.toMatch(/link|http/i);
  });

  it("a versão com link continua igual", () => {
    expect(firstContactPreview(input)).toContain("Toque no link para confirmar");
  });
});

describe("auditoria só para venda do PAP (dono, 09/11)", () => {
  it("padrão: só field_sale audita", () => {
    expect(AUDIT_ORIGINS_DEFAULT).toEqual(["field_sale"]);
    expect(saleOriginNeedsAudit("field_sale")).toBe(true);
    expect(saleOriginNeedsAudit("seller_portal")).toBe(false);
  });

  it("lista da empresa amplia, mas whatsapp_eva, import e partner_api nunca", () => {
    expect(saleOriginNeedsAudit("seller_portal", ["field_sale", "seller_portal"])).toBe(true);
    for (const o of ["whatsapp_eva", "import", "partner_api"] as const)
      expect(saleOriginNeedsAudit(o, [o])).toBe(false);
  });

  it("status origin_not_audited é aceito", () => {
    expect(
      firstContactResultSchema.safeParse({
        status: "origin_not_audited",
        message: "A confirmação pela Eva vale só para venda de campo.",
        scheduledFor: null,
      }).success,
    ).toBe(true);
  });
});
