import { beforeEach, describe, expect, it, vi } from "vitest";

// Dados fictícios.
const invoke = vi.fn();
const createManualCustomerFamily = vi.fn();
const query = {
  select: vi.fn(),
  eq: vi.fn(),
  order: vi.fn(),
};
const from = vi.fn();

vi.mock("../src/lib/supabase", () => ({ supabase: { functions: { invoke }, from } }));
vi.mock("../src/lib/customer-commands", () => ({ createManualCustomerFamily }));

const {
  draftBeneficiaries,
  loadActiveSellers,
  loadHouseholdPeople,
  matchFamilyMembers,
  parsePlanSaleQuote,
  PLAN_SALE_GENERIC_ERROR,
  quotePlanSale,
  registerFamilyForSale,
  sellPlan,
} = await import("../src/lib/plan-sale");

const HOLDER = "00000000-0000-4000-8000-0000000000b1";
const CHILD = "00000000-0000-4000-8000-0000000000b2";
const SPOUSE = "00000000-0000-4000-8000-0000000000b3";

const serverQuote = {
  organizationId: "00000000-0000-4000-8000-0000000000a1",
  offer: { id: "offer-1", code: "COMBO", name: "Proteção Funeral + Saúde" },
  pricingPending: true,
  lines: [
    {
      componentCode: "FUNERAL_ADHESION",
      productCode: "FUNERAL",
      label: "Adesão funerária por vida — demo",
      quantity: 3,
      unitAmountCents: "50000",
      totalAmountCents: "150000",
      cadence: "INSTALLMENT",
      installments: 10,
    },
  ],
  items: [
    {
      productCode: "FUNERAL",
      productName: "Plano Funerário",
      lives: 3,
      waitingPeriodDays: 90,
      firstCycleCents: "16500",
      recurringCents: "1500",
    },
  ],
  recurringTotalCents: "9480",
  grandFirstCycleCents: "24480",
};

function httpError(status: number, body: unknown) {
  return Object.assign(new Error("Edge Function returned a non-2xx status code"), {
    context: new Response(JSON.stringify(body), { status }),
  });
}

beforeEach(() => {
  invoke.mockReset();
  createManualCustomerFamily.mockReset();
  from.mockReset();
  query.select.mockReset().mockReturnValue(query);
  query.eq.mockReset().mockReturnValue(query);
  query.order.mockReset();
  from.mockReturnValue(query);
});

describe("cotação e venda pela plan-sale", () => {
  it("converte os centavos da resposta sem perder valor", () => {
    const quote = parsePlanSaleQuote(serverQuote);
    expect(quote.grandFirstCycleCents).toBe(24_480n);
    expect(quote.recurringTotalCents).toBe(9_480n);
    expect(quote.lines[0]?.totalAmountCents).toBe(150_000n);
    expect(quote.items[0]?.waitingPeriodDays).toBe(90);
    expect(quote.pricingPending).toBe(true);
  });

  it("cotação manda só escolhas, nunca preço", async () => {
    invoke.mockResolvedValue({ data: { ok: true, result: serverQuote }, error: null });
    const beneficiaries = draftBeneficiaries("COMBO", [
      {
        fullName: "Bruno",
        relationship: "FILHO",
        funeralCovered: true,
        telemedicineCovered: false,
      },
    ]);
    const quote = await quotePlanSale({
      tenantSlug: "luto-cruzeiro",
      offerCode: "COMBO",
      beneficiaries,
    });
    expect(quote.organizationId).toBe(serverQuote.organizationId);
    const [name, options] = invoke.mock.calls[0] as [string, { body: Record<string, unknown> }];
    expect(name).toBe("gestor-plan-sale");
    expect(options.body).toEqual({
      action: "quote",
      tenantSlug: "luto-cruzeiro",
      offerCode: "COMBO",
      beneficiaries: [
        { role: "PRIMARY_HOLDER", funeral: true, telemedicine: true },
        { role: "DEPENDENT", funeral: true, telemedicine: false },
      ],
    });
    const text = JSON.stringify(options.body);
    expect(text).not.toMatch(/Cents|price|Bruno/i);
  });

  it("venda devolve pedido e assinaturas", async () => {
    invoke.mockResolvedValue({
      data: {
        ok: true,
        result: {
          ...serverQuote,
          order: {
            id: "order-1",
            number: "ORD-000001",
            status: "AWAITING_SIGNATURE",
            duplicate: false,
            subscriptions: [
              {
                id: "sub-1",
                contractNumber: "CON-000001",
                productCode: "FUNERAL",
                waitingPeriodDays: 90,
                waitingPeriodEndsAt: "2027-01-15",
                members: 3,
              },
            ],
          },
        },
      },
      error: null,
    });
    const result = await sellPlan({
      tenantSlug: "luto-cruzeiro",
      offerCode: "FUNERAL_ONLY",
      householdId: "household-1",
      members: [{ personId: HOLDER, funeral: true, telemedicine: false }],
      billingDay: 10,
      sellerId: "seller-1",
      idempotencyKey: "venda-teste-0001",
    });
    expect(result.order.number).toBe("ORD-000001");
    expect(result.order.subscriptions[0]?.waitingPeriodEndsAt).toBe("2027-01-15");
    expect(result.quote.grandFirstCycleCents).toBe(24_480n);
    const [, options] = invoke.mock.calls[0] as [string, { body: Record<string, unknown> }];
    expect(options.body.action).toBe("sell");
    expect(Object.keys(options.body).sort()).toEqual(
      [
        "action",
        "billingDay",
        "householdId",
        "idempotencyKey",
        "members",
        "offerCode",
        "sellerId",
        "tenantSlug",
      ].sort(),
    );
  });

  it("mostra a mensagem em português da função e cai na genérica sem JSON", async () => {
    invoke.mockResolvedValueOnce({
      data: null,
      error: httpError(403, {
        error: {
          code: "FORBIDDEN",
          message: "Você não tem permissão para registrar vendas nesta empresa.",
        },
      }),
    });
    await expect(
      quotePlanSale({ tenantSlug: "luto-cruzeiro", offerCode: "COMBO", beneficiaries: [] }),
    ).rejects.toThrow("Você não tem permissão para registrar vendas nesta empresa.");

    invoke.mockResolvedValueOnce({ data: null, error: new Error("Failed to fetch") });
    await expect(
      quotePlanSale({ tenantSlug: "luto-cruzeiro", offerCode: "COMBO", beneficiaries: [] }),
    ).rejects.toThrow(PLAN_SALE_GENERIC_ERROR);
  });
});

describe("pessoas da família", () => {
  const people = [
    { personId: HOLDER, fullName: "Ana Teste", relationship: "TITULAR", isPrimary: true },
    { personId: CHILD, fullName: "Bruno Teste", relationship: "FILHO", isPrimary: false },
    { personId: SPOUSE, fullName: "Carla Teste", relationship: "DEPENDENTE", isPrimary: false },
  ];

  it("liga titular e dependentes digitados ao cadastro, respeitando a oferta", () => {
    expect(
      matchFamilyMembers("COMBO", people, [
        {
          fullName: " bruno  teste ",
          relationship: "filho",
          funeralCovered: true,
          telemedicineCovered: false,
        },
        {
          fullName: "Carla Teste",
          relationship: "",
          funeralCovered: false,
          telemedicineCovered: true,
        },
      ]),
    ).toEqual([
      { personId: HOLDER, funeral: true, telemedicine: true },
      { personId: CHILD, funeral: true, telemedicine: false },
      { personId: SPOUSE, funeral: false, telemedicine: true },
    ]);
    expect(matchFamilyMembers("FUNERAL_ONLY", people, [])).toEqual([
      { personId: HOLDER, funeral: true, telemedicine: false },
    ]);
  });

  it("recusa dependente que não está no cadastro ou homônimo com coberturas diferentes", () => {
    expect(() =>
      matchFamilyMembers("COMBO", people, [
        {
          fullName: "Diego Teste",
          relationship: "FILHO",
          funeralCovered: true,
          telemedicineCovered: true,
        },
      ]),
    ).toThrow("não encontrado no cadastro");
    expect(() =>
      matchFamilyMembers("COMBO", people, [
        {
          fullName: "Bruno Teste",
          relationship: "FILHO",
          funeralCovered: true,
          telemedicineCovered: true,
        },
        {
          fullName: "Bruno Teste",
          relationship: "FILHO",
          funeralCovered: true,
          telemedicineCovered: false,
        },
      ]),
    ).toThrow("mesmo nome e parentesco");
    expect(() => matchFamilyMembers("COMBO", people.slice(1), [])).toThrow("Titular");
  });

  it("lê o cadastro e os vendedores ativos pela RLS do usuário", async () => {
    query.eq.mockReturnValueOnce(
      Promise.resolve({
        data: [
          {
            person_id: HOLDER,
            relationship: "TITULAR",
            is_primary: true,
            left_at: null,
            people: { full_name: "Ana Teste" },
          },
          {
            person_id: CHILD,
            relationship: "FILHO",
            is_primary: false,
            left_at: "2026-01-01",
            people: { full_name: "Bruno Teste" },
          },
        ],
        error: null,
      }),
    );
    await expect(loadHouseholdPeople("household-1")).resolves.toEqual([
      { personId: HOLDER, fullName: "Ana Teste", relationship: "TITULAR", isPrimary: true },
    ]);
    expect(from).toHaveBeenCalledWith("household_members");

    query.order.mockResolvedValueOnce({
      data: [{ id: "seller-1", full_name: "Vendedora Teste" }],
      error: null,
    });
    await expect(loadActiveSellers("org-1")).resolves.toEqual([
      { id: "seller-1", name: "Vendedora Teste" },
    ]);
    expect(from).toHaveBeenLastCalledWith("v_team_summary");
    expect(query.eq).toHaveBeenCalledWith("organization_id", "org-1");
    expect(query.eq).toHaveBeenCalledWith("status", "ACTIVE");
  });

  it("cadastra a família como venda nova e só mostra mensagens seguras", async () => {
    createManualCustomerFamily.mockResolvedValueOnce({ householdId: "household-1" });
    await expect(
      registerFamilyForSale({
        organizationId: "org-1",
        sellerId: "seller-1",
        holder: {
          fullName: " Ana Teste ",
          cpf: "123.456.789-09",
          birthDate: "1980-01-01",
          phone: "41999990000",
          email: "ana@example.test",
        },
        dependents: [{ fullName: "Bruno Teste", relationship: "FILHO" }],
      }),
    ).resolves.toBe("household-1");
    const payload = createManualCustomerFamily.mock.calls[0]?.[0] as Record<string, unknown>;
    expect(payload).toMatchObject({
      organizationId: "org-1",
      sellerId: "seller-1",
      customerOrigin: "NEW_ACQUISITION",
      titular: {
        fullName: "Ana Teste",
        contacts: [
          { kind: "WHATSAPP", value: "41999990000", isPrimary: true },
          { kind: "EMAIL", value: "ana@example.test" },
        ],
      },
      dependents: [{ fullName: "Bruno Teste", relationship: "FILHO" }],
    });

    createManualCustomerFamily.mockRejectedValueOnce(
      httpError(422, {
        error: { message: "Já existe um cliente com este CPF nesta organização." },
      }),
    );
    await expect(
      registerFamilyForSale({
        organizationId: "org-1",
        sellerId: "seller-1",
        holder: { fullName: "Ana", cpf: "1", birthDate: "", phone: "", email: "" },
        dependents: [],
      }),
    ).rejects.toThrow("Já existe um cliente com este CPF");

    createManualCustomerFamily.mockRejectedValueOnce(
      httpError(422, { error: { message: 'invalid input syntax for type uuid: "x"' } }),
    );
    await expect(
      registerFamilyForSale({
        organizationId: "org-1",
        sellerId: "seller-1",
        holder: { fullName: "Ana", cpf: "1", birthDate: "", phone: "", email: "" },
        dependents: [],
      }),
    ).rejects.toThrow("Não foi possível cadastrar a família. Confira os dados.");
  });
});
