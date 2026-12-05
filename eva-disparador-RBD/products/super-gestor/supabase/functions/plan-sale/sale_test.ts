import {
  assembleCatalog,
  assertSellAllowed,
  buildOrderCommand,
  buildSaleQuote,
  describeError,
  parsePlanSaleRequest,
  quoteView,
  resolveCoverage,
  SaleDatabaseError,
  SaleInputError,
  todayInSaoPaulo,
  type CatalogRows,
  type HouseholdMemberRow,
} from "./sale.ts";

// Dados fictícios. Os valores do catálogo são os de demonstração do
// provisionamento (202609200014), não preços aprovados pelo cliente.
const ORG = "00000000-0000-4000-8000-0000000000a1";
const HOUSEHOLD = "00000000-0000-4000-8000-0000000000f1";
const HOLDER = "00000000-0000-4000-8000-0000000000b1";
const CHILD = "00000000-0000-4000-8000-0000000000b2";
const SPOUSE = "00000000-0000-4000-8000-0000000000b3";
const OUTSIDER = "00000000-0000-4000-8000-0000000000b9";
const ACTOR = "00000000-0000-4000-8000-0000000000c1";
const TODAY = "2026-10-17";
const NOW = new Date("2026-10-17T15:00:00.000Z");

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, message = "valores diferentes") {
  const a = JSON.stringify(actual, (_key, value: unknown) =>
    typeof value === "bigint" ? `${value}n` : value,
  );
  const b = JSON.stringify(expected, (_key, value: unknown) =>
    typeof value === "bigint" ? `${value}n` : value,
  );
  if (a !== b) throw new Error(`${message}: ${a} !== ${b}`);
}

function assertThrows(fn: () => unknown, text: string, status?: number) {
  try {
    fn();
  } catch (error) {
    assert(error instanceof SaleInputError, `esperava SaleInputError, veio ${String(error)}`);
    assert(error.message.includes(text), `mensagem "${error.message}" sem "${text}"`);
    if (status !== undefined) assertEquals(error.status, status, "status");
    return;
  }
  throw new Error(`não lançou: ${text}`);
}

function catalogRows(overrides: Partial<CatalogRows> = {}): CatalogRows {
  return {
    offer: {
      id: "00000000-0000-4000-8000-0000000000e3",
      code: "COMBO",
      name: "Proteção Funeral + Saúde",
      offer_type: "COMBO",
      status: "ACTIVE",
      effective_from: "2026-10-01",
      effective_to: null,
    },
    offerItems: [
      {
        product_version_id: "00000000-0000-4000-8000-000000000021",
        pricing_rule_id: "00000000-0000-4000-8000-000000000031",
        sort_order: 1,
      },
      {
        product_version_id: "00000000-0000-4000-8000-000000000022",
        pricing_rule_id: "00000000-0000-4000-8000-000000000032",
        sort_order: 2,
      },
    ],
    versions: [
      {
        id: "00000000-0000-4000-8000-000000000021",
        product_id: "00000000-0000-4000-8000-000000000011",
        name: "Plano Funerário v1",
        status: "ACTIVE",
        waiting_period_days: 90,
        terms_snapshot: { draft: true, productionBlocked: true },
      },
      {
        id: "00000000-0000-4000-8000-000000000022",
        product_id: "00000000-0000-4000-8000-000000000012",
        name: "Telemedicina v1",
        status: "ACTIVE",
        waiting_period_days: 0,
        terms_snapshot: {},
      },
    ],
    products: [
      {
        id: "00000000-0000-4000-8000-000000000011",
        name: "Plano Funerário",
        product_type: "FUNERAL",
        status: "ACTIVE",
      },
      {
        id: "00000000-0000-4000-8000-000000000012",
        name: "Telemedicina MobiMedical",
        product_type: "TELEMEDICINE",
        status: "ACTIVE",
      },
    ],
    rules: [
      {
        id: "00000000-0000-4000-8000-000000000031",
        product_version_id: "00000000-0000-4000-8000-000000000021",
        status: "ACTIVE",
        effective_from: "2026-10-01",
        effective_to: null,
        metadata: { demo: true, productionPricePending: true },
      },
      {
        id: "00000000-0000-4000-8000-000000000032",
        product_version_id: "00000000-0000-4000-8000-000000000022",
        status: "ACTIVE",
        effective_from: "2026-10-01",
        effective_to: null,
        metadata: {},
      },
    ],
    components: [
      {
        id: "00000000-0000-4000-8000-000000000041",
        pricing_rule_id: "00000000-0000-4000-8000-000000000031",
        code: "FUNERAL_ADHESION",
        label: "Adesão funerária por vida — demo",
        component_type: "INSTALLMENT_PER_PERSON",
        amount_cents: 50000,
        basis_points: null,
        installments: 10,
        base_component_code: null,
        applies_to_roles: ["PRIMARY_HOLDER", "SECONDARY_HOLDER", "DEPENDENT"],
        required: true,
        selected_by_default: true,
        sort_order: 1,
        metadata: { demo: true },
      },
      {
        id: "00000000-0000-4000-8000-000000000042",
        pricing_rule_id: "00000000-0000-4000-8000-000000000031",
        code: "FUNERAL_MAINTENANCE",
        label: "Manutenção mensal — demo",
        component_type: "RECURRING_PERCENTAGE_OF_BASE",
        amount_cents: null,
        basis_points: 100,
        installments: null,
        base_component_code: "FUNERAL_ADHESION",
        applies_to_roles: [],
        required: true,
        selected_by_default: true,
        sort_order: 2,
        metadata: {},
      },
      {
        id: "00000000-0000-4000-8000-000000000043",
        pricing_rule_id: "00000000-0000-4000-8000-000000000032",
        code: "TELEMEDICINE_MONTHLY",
        label: "Telemedicina por vida — demo",
        component_type: "RECURRING_PER_PERSON",
        amount_cents: "3990",
        basis_points: null,
        installments: null,
        base_component_code: null,
        applies_to_roles: ["TELEMEDICINE_BENEFICIARY"],
        required: true,
        selected_by_default: true,
        sort_order: 1,
        metadata: {},
      },
      {
        id: "00000000-0000-4000-8000-000000000044",
        pricing_rule_id: "00000000-0000-4000-8000-000000000031",
        code: "FUNERAL_EXTRA_SERVICE",
        label: "Opcional fixo — demo",
        component_type: "ADDON_FIXED",
        amount_cents: 2500,
        basis_points: null,
        installments: null,
        base_component_code: null,
        applies_to_roles: [],
        required: false,
        selected_by_default: false,
        sort_order: 3,
        metadata: {},
      },
    ],
    ...overrides,
  };
}

const householdMembers: HouseholdMemberRow[] = [
  { person_id: HOLDER, relationship: "TITULAR", is_primary: true, left_at: null },
  { person_id: CHILD, relationship: "FILHO", is_primary: false, left_at: null },
  { person_id: SPOUSE, relationship: "CONJUGE", is_primary: false, left_at: null },
  { person_id: OUTSIDER, relationship: "EX", is_primary: false, left_at: "2026-01-01" },
];
const household = {
  row: { id: HOUSEHOLD, status: "ACTIVE", primary_person_id: HOLDER },
  members: householdMembers,
};

function sellBody(extra: Record<string, unknown> = {}) {
  return {
    action: "sell",
    tenantSlug: "luto-cruzeiro",
    offerCode: "COMBO",
    householdId: HOUSEHOLD,
    billingDay: 10,
    idempotencyKey: "venda-0001-teste",
    members: [
      { personId: HOLDER, funeral: true, telemedicine: true },
      { personId: CHILD, funeral: true, telemedicine: true },
      { personId: SPOUSE, funeral: true, telemedicine: false },
    ],
    ...extra,
  };
}

Deno.test("recusa qualquer valor de preço vindo do navegador", () => {
  for (const field of [
    "pricingSnapshot",
    "totalFirstCycleCents",
    "items",
    "amountCents",
    "quote",
  ]) {
    assertThrows(
      () => parsePlanSaleRequest(sellBody({ [field]: "1" })),
      "O preço é calculado no servidor",
    );
  }
  assertThrows(
    () => parsePlanSaleRequest(sellBody({ actorProfileId: ACTOR })),
    "O preço é calculado no servidor",
  );
});

Deno.test("valida a venda: família, vencimento, chave e oferta", () => {
  assertThrows(
    () => parsePlanSaleRequest(sellBody({ householdId: undefined })),
    "Informe a família",
  );
  assertThrows(() => parsePlanSaleRequest(sellBody({ billingDay: 29 })), "entre 1 e 28");
  assertThrows(() => parsePlanSaleRequest(sellBody({ billingDay: 0 })), "entre 1 e 28");
  assertThrows(
    () => parsePlanSaleRequest(sellBody({ billingDay: undefined })),
    "dia de vencimento",
  );
  assertThrows(() => parsePlanSaleRequest(sellBody({ idempotencyKey: "x" })), "idempotência");
  assertThrows(() => parsePlanSaleRequest(sellBody({ idempotencyKey: undefined })), "idempotência");
  assertThrows(() => parsePlanSaleRequest(sellBody({ offerCode: "OUTRA" })), "Oferta inválida");
  assertThrows(() => parsePlanSaleRequest(sellBody({ offerCode: undefined })), "Escolha a oferta");
  assertThrows(() => parsePlanSaleRequest(sellBody({ tenantSlug: "../x" })), "tenantSlug");
  assertThrows(() => parsePlanSaleRequest(sellBody({ action: "delete" })), "Ação inválida");
  assertThrows(
    () =>
      parsePlanSaleRequest(
        sellBody({
          members: [
            { personId: HOLDER, funeral: true, telemedicine: true },
            { personId: HOLDER, funeral: true, telemedicine: false },
          ],
        }),
      ),
    "Pessoa repetida",
  );
  assertThrows(
    () =>
      parsePlanSaleRequest(
        sellBody({ members: [{ personId: "abc", funeral: true, telemedicine: true }] }),
      ),
    "Pessoa inválida",
  );
  const parsed = parsePlanSaleRequest(sellBody({ billingDay: "5", sellerId: ACTOR.toUpperCase() }));
  assertEquals(parsed.billingDay, 5);
  assertEquals(parsed.sellerId, ACTOR);
});

Deno.test("cotação sem família exige um titular e não aceita pessoa cadastrada", () => {
  const quoteBody = {
    action: "quote",
    tenantSlug: "luto-cruzeiro",
    offerCode: "FUNERAL_ONLY",
    beneficiaries: [{ role: "PRIMARY_HOLDER", funeral: true, telemedicine: false }],
  };
  assertEquals(parsePlanSaleRequest(quoteBody).beneficiaries?.length, 1);
  assertThrows(
    () =>
      parsePlanSaleRequest({
        ...quoteBody,
        beneficiaries: [{ role: "DEPENDENT", funeral: true, telemedicine: false }],
      }),
    "exatamente um titular",
  );
  assertThrows(
    () => parsePlanSaleRequest({ ...quoteBody, householdId: HOUSEHOLD }),
    "pelo cadastro",
  );
  assertThrows(
    () =>
      parsePlanSaleRequest({
        ...quoteBody,
        action: "sell",
        billingDay: 5,
        idempotencyKey: "venda-0002-teste",
      }),
    "Cadastre a família",
  );
});

Deno.test("catálogo marca preço pendente e recusa oferta inativa", () => {
  const catalog = assembleCatalog(catalogRows(), TODAY);
  assertEquals(
    catalog.items.map((item) => item.productCode),
    ["FUNERAL", "TELEMEDICINE"],
  );
  assertEquals(catalog.items[0]?.waitingPeriodDays, 90);
  assert(catalog.pricingPending, "preço de demonstração fica pendente");
  assertThrows(() => assertSellAllowed("production", catalog), "bloqueada em produção", 409);
  assertSellAllowed("staging", catalog);
  assertSellAllowed(undefined, catalog);

  const base = catalogRows();
  assertThrows(
    () => assembleCatalog({ ...base, offer: { ...base.offer!, status: "RETIRED" } }, TODAY),
    "Oferta não encontrada",
    404,
  );
  assertThrows(
    () =>
      assembleCatalog({ ...base, offer: { ...base.offer!, effective_from: "2026-10-18" } }, TODAY),
    "Oferta não encontrada",
  );
  assertThrows(() => assembleCatalog({ ...base, rules: base.rules.slice(1) }, TODAY), "incompleto");
  assertThrows(
    () =>
      assembleCatalog(
        {
          ...base,
          components: base.components.map((row) => ({ ...row, component_type: "MAGIC" })),
        },
        TODAY,
      ),
    "componente desconhecido",
  );
});

Deno.test("preço calculado no servidor por produto, só com as pessoas cobertas", () => {
  const catalog = assembleCatalog(catalogRows(), TODAY);
  const request = parsePlanSaleRequest(sellBody());
  const people = resolveCoverage(request, ["FUNERAL", "TELEMEDICINE"], household);
  assertEquals(
    people.map((person) => `${person.role}:${person.funeral}:${person.telemedicine}`),
    ["PRIMARY_HOLDER:true:true", "DEPENDENT:true:true", "DEPENDENT:true:false"],
  );
  const quote = buildSaleQuote(catalog, people, [], NOW);
  // Funeral: 3 vidas x 500,00 em 10 parcelas = 150,00 + manutenção 1% de 1.500,00 = 15,00.
  assertEquals(quote.items[0]?.quote.grandFirstCycleCents, 16_500n);
  assertEquals(quote.items[0]?.quote.recurringTotalCents, 1_500n);
  // Telemedicina: 2 vidas x 39,90.
  assertEquals(quote.items[1]?.quote.grandFirstCycleCents, 7_980n);
  assertEquals(quote.grandFirstCycleCents, 24_480n);
  assertEquals(quote.recurringTotalCents, 9_480n);

  const withOptional = buildSaleQuote(catalog, people, ["FUNERAL_EXTRA_SERVICE"], NOW);
  assertEquals(withOptional.grandFirstCycleCents, 26_980n);
  assertThrows(() => buildSaleQuote(catalog, people, ["OUTRO_OPCIONAL"], NOW), "Opcional inválido");
});

Deno.test("sem lista de pessoas a família inteira (ativa) fica coberta", () => {
  const request = parsePlanSaleRequest(sellBody({ members: undefined }));
  const people = resolveCoverage(request, ["FUNERAL"], household);
  assertEquals(
    people.map((person) => person.personId),
    [HOLDER, CHILD, SPOUSE],
  );
  assert(
    people.every((person) => person.funeral && !person.telemedicine),
    "só o produto da oferta",
  );
});

Deno.test("pessoa de fora da família ou família de outra empresa é recusada", () => {
  const request = parsePlanSaleRequest(
    sellBody({ members: [{ personId: OUTSIDER, funeral: true, telemedicine: false }] }),
  );
  assertThrows(
    () => resolveCoverage(request, ["FUNERAL"], household),
    "não pertence a esta família",
  );
  assertThrows(
    () =>
      resolveCoverage(parsePlanSaleRequest(sellBody()), ["FUNERAL"], { row: null, members: [] }),
    "Família não encontrada",
    404,
  );
});

Deno.test("produto sem pessoa coberta pede ao menos uma pessoa", () => {
  const catalog = assembleCatalog(catalogRows(), TODAY);
  const request = parsePlanSaleRequest(
    sellBody({ members: [{ personId: HOLDER, funeral: true, telemedicine: false }] }),
  );
  const people = resolveCoverage(request, ["FUNERAL", "TELEMEDICINE"], household);
  assertThrows(() => buildSaleQuote(catalog, people, [], NOW), "a telemedicina");
});

Deno.test("comando do pedido leva o preço do servidor e os beneficiários", () => {
  const catalog = assembleCatalog(catalogRows(), TODAY);
  const request = parsePlanSaleRequest(sellBody());
  const people = resolveCoverage(request, ["FUNERAL", "TELEMEDICINE"], household);
  const quote = buildSaleQuote(catalog, people, [], NOW);
  const command = buildOrderCommand(request, catalog, quote, {
    organizationId: ORG,
    actorProfileId: ACTOR,
    correlationId: "00000000-0000-4000-8000-0000000000d1",
    requestId: "req-1",
  });
  assertEquals(command.actorProfileId, ACTOR);
  assertEquals(command.totalFirstCycleCents, "24480");
  assertEquals(command.recurringTotalCents, "9480");
  assertEquals(command.billingDay, 10);
  assertEquals(command.offerId, "00000000-0000-4000-8000-0000000000e3");
  const items = command.items as Array<Record<string, unknown>>;
  assertEquals(
    items.map((item) => [item.productCode, item.firstCycleCents, item.recurringCents]),
    [
      ["FUNERAL", "16500", "1500"],
      ["TELEMEDICINE", "7980", "7980"],
    ],
  );
  assertEquals(
    items.map((item) => (item.members as Array<{ personId: string }>).map((m) => m.personId)),
    [
      [HOLDER, CHILD, SPOUSE],
      [HOLDER, CHILD],
    ],
  );
  assert(!("sellerId" in command), "sem vendedor informado, o banco usa o do usuário");
  JSON.stringify(command); // sem bigint: serializa para o RPC
});

Deno.test("resposta da cotação não traz dados pessoais", () => {
  const catalog = assembleCatalog(catalogRows(), TODAY);
  const request = parsePlanSaleRequest(sellBody());
  const quote = buildSaleQuote(
    catalog,
    resolveCoverage(request, ["FUNERAL", "TELEMEDICINE"], household),
    [],
    NOW,
  );
  const view = quoteView(catalog, quote);
  const text = JSON.stringify(view);
  assert(!text.includes(HOLDER) && !text.includes(CHILD), "sem ids de pessoas");
  assertEquals(view.grandFirstCycleCents, "24480");
  assertEquals(
    view.items.map((item) => item.lives),
    [3, 2],
  );
  assertEquals(view.pricingPending, true);
});

Deno.test("erros do banco viram mensagens fixas, sem vazar o texto original", () => {
  assertEquals(
    describeError(new SaleDatabaseError({ message: "Sales permission required", code: "42501" })),
    {
      status: 403,
      code: "FORBIDDEN",
      message: "Você não tem permissão para registrar vendas nesta empresa.",
    },
  );
  assertEquals(
    describeError(
      new SaleDatabaseError({ message: "Família não encontrada nesta empresa.", code: "22023" }),
    ).status,
    404,
  );
  const leaked = describeError(
    new SaleDatabaseError({
      message: 'duplicate key value violates unique constraint "x" (cpf_hash)=(abc)',
      code: "23505",
    }),
  );
  assertEquals(leaked.status, 500);
  assert(!leaked.message.includes("cpf"), "mensagem genérica");
  assertEquals(describeError(new Error("qualquer coisa")).status, 500);
  assertEquals(
    describeError(new SaleInputError("Sessão expirada. Entre de novo.", 401)).code,
    "UNAUTHORIZED",
  );
});

Deno.test("data da venda no fuso de São Paulo", () => {
  assertEquals(todayInSaoPaulo(new Date("2026-10-18T02:30:00.000Z")), "2026-10-17");
  assertEquals(todayInSaoPaulo(new Date("2026-10-18T03:30:00.000Z")), "2026-10-18");
});
