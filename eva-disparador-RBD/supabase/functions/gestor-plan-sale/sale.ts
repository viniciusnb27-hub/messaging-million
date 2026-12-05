// Regras puras da venda do plano (sem APIs do Deno, para rodar nos testes).
//
// O navegador manda só escolhas (oferta, família, quem fica coberto em cada
// produto, opcionais, vendedor e dia de vencimento). O preço sai do catálogo
// da empresa e do motor de packages/domain (cópia em ./pricing.ts); qualquer
// campo de valor no corpo é recusado.

import {
  calculateQuote,
  PRICING_COMPONENT_TYPES,
  type BeneficiaryInput,
  type PersonRole,
  type PricingComponent,
  type PricingComponentType,
  type PricingQuote,
  type ProductCode,
  type QuoteLine,
} from "./pricing.ts";

export type PlanSaleAction = "quote" | "sell";
export type OfferCode = "FUNERAL_ONLY" | "TELEMEDICINE_ONLY" | "COMBO";
export type MemberRole = "PRIMARY_HOLDER" | "DEPENDENT";

/** Erro de entrada: a mensagem (em português) pode ir para a tela. */
export class SaleInputError extends Error {
  readonly status: number;
  constructor(message: string, status = 422) {
    super(message);
    this.status = status;
  }
}

/** Erro devolvido pelo banco; a mensagem original nunca vai para a tela. */
export class SaleDatabaseError extends Error {
  readonly databaseMessage: string;
  readonly databaseCode: string;
  constructor(error: { message?: unknown; code?: unknown }) {
    super("database error");
    this.databaseMessage = typeof error.message === "string" ? error.message : "";
    this.databaseCode = typeof error.code === "string" ? error.code : "";
  }
}

export const MAX_BENEFICIARIES = 30;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const slugPattern = /^[a-z0-9][a-z0-9-]{0,79}$/;
const componentCodePattern = /^[A-Z0-9_]{1,60}$/;
const idempotencyPattern = /^[A-Za-z0-9:_-]{8,200}$/;
const offerCodes: readonly OfferCode[] = ["FUNERAL_ONLY", "TELEMEDICINE_ONLY", "COMBO"];

/** Campos de valor que o navegador não pode mandar: o preço é do servidor. */
export const FORBIDDEN_PRICE_FIELDS = [
  "pricingSnapshot",
  "totalFirstCycleCents",
  "recurringTotalCents",
  "items",
  "quote",
  "price",
  "priceCents",
  "amountCents",
  "firstCycleCents",
  "recurringCents",
  "actorProfileId",
] as const;

export interface CoverageChoice {
  funeral: boolean;
  telemedicine: boolean;
}

export interface MemberChoice extends CoverageChoice {
  personId: string;
}

export interface DraftBeneficiary extends CoverageChoice {
  role: MemberRole;
}

export interface PlanSaleRequest {
  action: PlanSaleAction;
  tenantSlug: string;
  organizationId?: string;
  offerId?: string;
  offerCode?: OfferCode;
  householdId?: string;
  members?: MemberChoice[];
  beneficiaries?: DraftBeneficiary[];
  selectedComponentCodes: string[];
  sellerId?: string;
  salesIntentId?: string;
  billingDay?: number;
  idempotencyKey?: string;
}

function optionalUuid(body: Record<string, unknown>, field: string, message: string) {
  const raw = body[field];
  if (raw === undefined || raw === null || raw === "") return undefined;
  if (typeof raw !== "string" || !uuidPattern.test(raw.trim())) {
    throw new SaleInputError(message);
  }
  return raw.trim().toLowerCase();
}

function booleanField(value: unknown, message: string): boolean {
  if (typeof value !== "boolean") throw new SaleInputError(message);
  return value;
}

function parseMembers(raw: unknown): MemberChoice[] | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > MAX_BENEFICIARIES) {
    throw new SaleInputError("Lista de pessoas inválida.");
  }
  const seen = new Set<string>();
  return raw.map((value: unknown) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw new SaleInputError("Lista de pessoas inválida.");
    }
    const item = value as Record<string, unknown>;
    const personId = optionalUuid(item, "personId", "Pessoa inválida.");
    if (!personId) throw new SaleInputError("Pessoa inválida.");
    if (seen.has(personId)) throw new SaleInputError("Pessoa repetida na venda.");
    seen.add(personId);
    return {
      personId,
      funeral: booleanField(item.funeral, "Escolha se a pessoa tem cobertura funeral."),
      telemedicine: booleanField(item.telemedicine, "Escolha se a pessoa tem telemedicina."),
    };
  });
}

function parseBeneficiaries(raw: unknown): DraftBeneficiary[] | undefined {
  if (raw === undefined || raw === null) return undefined;
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > MAX_BENEFICIARIES) {
    throw new SaleInputError("Lista de pessoas inválida.");
  }
  const parsed = raw.map((value: unknown): DraftBeneficiary => {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw new SaleInputError("Lista de pessoas inválida.");
    }
    const item = value as Record<string, unknown>;
    const role = item.role;
    if (role !== "PRIMARY_HOLDER" && role !== "DEPENDENT") {
      throw new SaleInputError("Papel da pessoa inválido.");
    }
    return {
      role,
      funeral: booleanField(item.funeral, "Escolha se a pessoa tem cobertura funeral."),
      telemedicine: booleanField(item.telemedicine, "Escolha se a pessoa tem telemedicina."),
    };
  });
  if (parsed.filter((item) => item.role === "PRIMARY_HOLDER").length !== 1) {
    throw new SaleInputError("Informe exatamente um titular.");
  }
  return parsed;
}

function parseComponentCodes(raw: unknown): string[] {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw) || raw.length > 20) throw new SaleInputError("Opcionais inválidos.");
  const codes = raw.map((value: unknown) => {
    if (typeof value !== "string" || !componentCodePattern.test(value)) {
      throw new SaleInputError("Opcionais inválidos.");
    }
    return value;
  });
  return [...new Set(codes)];
}

export function parsePlanSaleRequest(body: Record<string, unknown>): PlanSaleRequest {
  const forbidden = FORBIDDEN_PRICE_FIELDS.filter((field) => field in body);
  if (forbidden.length > 0) {
    throw new SaleInputError("O preço é calculado no servidor; não envie valores na venda.");
  }

  const action = body.action;
  if (action !== "quote" && action !== "sell") throw new SaleInputError("Ação inválida.");

  const tenantSlug = typeof body.tenantSlug === "string" ? body.tenantSlug.trim() : "";
  if (!slugPattern.test(tenantSlug)) throw new SaleInputError("Empresa (tenantSlug) inválida.");

  const offerId = optionalUuid(body, "offerId", "Oferta inválida.");
  let offerCode: OfferCode | undefined;
  if (body.offerCode !== undefined && body.offerCode !== null && body.offerCode !== "") {
    if (!offerCodes.includes(body.offerCode as OfferCode)) {
      throw new SaleInputError("Oferta inválida.");
    }
    offerCode = body.offerCode as OfferCode;
  }
  if (!offerId && !offerCode) throw new SaleInputError("Escolha a oferta.");

  const householdId = optionalUuid(body, "householdId", "Família inválida.");
  const members = parseMembers(body.members);
  const beneficiaries = parseBeneficiaries(body.beneficiaries);
  if (members && !householdId) throw new SaleInputError("Informe a família das pessoas.");
  if (beneficiaries && householdId) {
    throw new SaleInputError("Com família cadastrada, informe as pessoas pelo cadastro.");
  }
  if (!householdId && !beneficiaries) throw new SaleInputError("Informe a família.");

  let billingDay: number | undefined;
  if (body.billingDay !== undefined && body.billingDay !== null && body.billingDay !== "") {
    const value = typeof body.billingDay === "string" ? Number(body.billingDay) : body.billingDay;
    if (typeof value !== "number" || !Number.isInteger(value) || value < 1 || value > 28) {
      throw new SaleInputError("Dia de vencimento deve ser entre 1 e 28.");
    }
    billingDay = value;
  }

  let idempotencyKey: string | undefined;
  if (body.idempotencyKey !== undefined && body.idempotencyKey !== null) {
    if (typeof body.idempotencyKey !== "string" || !idempotencyPattern.test(body.idempotencyKey)) {
      throw new SaleInputError("Chave de idempotência inválida.");
    }
    idempotencyKey = body.idempotencyKey;
  }

  if (action === "sell") {
    if (!householdId) throw new SaleInputError("Cadastre a família antes de vender.");
    if (billingDay === undefined) throw new SaleInputError("Escolha o dia de vencimento.");
    if (!idempotencyKey) throw new SaleInputError("Chave de idempotência é obrigatória.");
  }

  const request: PlanSaleRequest = {
    action,
    tenantSlug,
    selectedComponentCodes: parseComponentCodes(body.selectedComponentCodes),
  };
  const organizationId = optionalUuid(body, "organizationId", "Empresa inválida.");
  const sellerId = optionalUuid(body, "sellerId", "Vendedor inválido.");
  const salesIntentId = optionalUuid(body, "salesIntentId", "Interesse de venda inválido.");
  if (organizationId) request.organizationId = organizationId;
  if (offerId) request.offerId = offerId;
  if (offerCode) request.offerCode = offerCode;
  if (householdId) request.householdId = householdId;
  if (members) request.members = members;
  if (beneficiaries) request.beneficiaries = beneficiaries;
  if (sellerId) request.sellerId = sellerId;
  if (salesIntentId) request.salesIntentId = salesIntentId;
  if (billingDay !== undefined) request.billingDay = billingDay;
  if (idempotencyKey) request.idempotencyKey = idempotencyKey;
  return request;
}

// ---------------------------------------------------------------------------
// Catálogo
// ---------------------------------------------------------------------------

export interface OfferRow {
  id: string;
  code: string;
  name: string;
  offer_type: string;
  status: string;
  effective_from: string;
  effective_to: string | null;
}

export interface OfferItemRow {
  product_version_id: string;
  pricing_rule_id: string;
  sort_order: number | null;
}

export interface ProductVersionRow {
  id: string;
  product_id: string;
  name: string;
  status: string;
  waiting_period_days: number | null;
  terms_snapshot: Record<string, unknown> | null;
}

export interface ProductRow {
  id: string;
  name: string;
  product_type: string;
  status: string;
}

export interface PricingRuleRow {
  id: string;
  product_version_id: string;
  status: string;
  effective_from: string;
  effective_to: string | null;
  metadata: Record<string, unknown> | null;
}

export interface PricingComponentRow {
  id: string;
  pricing_rule_id: string;
  code: string;
  label: string;
  component_type: string;
  amount_cents: number | string | null;
  basis_points: number | null;
  installments: number | null;
  base_component_code: string | null;
  applies_to_roles: string[] | null;
  required: boolean;
  selected_by_default: boolean;
  sort_order: number | null;
  metadata: Record<string, unknown> | null;
}

export interface CatalogRows {
  offer: OfferRow | null;
  offerItems: OfferItemRow[];
  versions: ProductVersionRow[];
  products: ProductRow[];
  rules: PricingRuleRow[];
  components: PricingComponentRow[];
}

export interface CatalogItem {
  productId: string;
  productVersionId: string;
  pricingRuleId: string;
  productCode: ProductCode;
  productName: string;
  waitingPeriodDays: number;
  pricingPending: boolean;
  components: PricingComponent[];
}

export interface Catalog {
  offerId: string;
  offerCode: string;
  offerName: string;
  items: CatalogItem[];
  pricingPending: boolean;
}

function flagged(value: Record<string, unknown> | null | undefined, keys: readonly string[]) {
  return keys.some((key) => value?.[key] === true);
}

const pendingKeys = ["demo", "draft", "productionPricePending", "productionBlocked"] as const;

function withinDates(from: string, to: string | null, today: string) {
  return from <= today && (to === null || to >= today);
}

function toComponent(row: PricingComponentRow, productCode: ProductCode): PricingComponent {
  if (!PRICING_COMPONENT_TYPES.includes(row.component_type as PricingComponentType)) {
    throw new SaleInputError("Preço do produto com componente desconhecido.");
  }
  const component: PricingComponent = {
    id: row.id,
    code: row.code,
    productCode,
    label: row.label,
    type: row.component_type as PricingComponentType,
    required: row.required === true,
    selectedByDefault: row.selected_by_default === true,
    metadata: row.metadata ?? {},
  };
  if (row.amount_cents !== null && row.amount_cents !== undefined) {
    const text = String(row.amount_cents);
    if (!/^\d{1,15}$/.test(text)) throw new SaleInputError("Preço do produto inválido.");
    component.amountCents = BigInt(text);
  }
  if (row.basis_points !== null && row.basis_points !== undefined) {
    component.basisPoints = row.basis_points;
  }
  if (row.installments !== null && row.installments !== undefined) {
    component.installments = row.installments;
  }
  if (row.base_component_code) component.baseComponentCode = row.base_component_code;
  if (row.applies_to_roles && row.applies_to_roles.length > 0) {
    component.appliesToRoles = [...row.applies_to_roles];
  }
  return component;
}

/** Monta o catálogo da oferta a partir das linhas lidas (todas já filtradas pela empresa). */
export function assembleCatalog(rows: CatalogRows, today: string): Catalog {
  const offer = rows.offer;
  if (
    !offer ||
    offer.status !== "ACTIVE" ||
    !withinDates(offer.effective_from, offer.effective_to, today)
  ) {
    throw new SaleInputError("Oferta não encontrada ou inativa nesta empresa.", 404);
  }
  if (rows.offerItems.length === 0) throw new SaleInputError("Oferta sem produtos cadastrados.");

  const items = [...rows.offerItems]
    .sort((a, b) => (a.sort_order ?? 0) - (b.sort_order ?? 0))
    .map((offerItem): CatalogItem => {
      const version = rows.versions.find((row) => row.id === offerItem.product_version_id);
      const product = version && rows.products.find((row) => row.id === version.product_id);
      const rule = rows.rules.find(
        (row) => row.id === offerItem.pricing_rule_id && row.product_version_id === version?.id,
      );
      if (!version || !product || !rule) {
        throw new SaleInputError("Oferta com produto ou preço incompleto.");
      }
      if (product.product_type !== "FUNERAL" && product.product_type !== "TELEMEDICINE") {
        throw new SaleInputError("Oferta com produto desconhecido.");
      }
      if (
        product.status !== "ACTIVE" ||
        version.status !== "ACTIVE" ||
        rule.status !== "ACTIVE" ||
        !withinDates(rule.effective_from, rule.effective_to, today)
      ) {
        throw new SaleInputError("Produto ou preço inativo nesta empresa.");
      }
      const productCode = product.product_type;
      const componentRows = rows.components
        .filter((row) => row.pricing_rule_id === rule.id)
        .sort((a, b) => (a.sort_order ?? 0) - (b.sort_order ?? 0));
      if (componentRows.length === 0) throw new SaleInputError("Preço do produto não cadastrado.");
      return {
        productId: product.id,
        productVersionId: version.id,
        pricingRuleId: rule.id,
        productCode,
        productName: product.name,
        waitingPeriodDays: Math.max(0, version.waiting_period_days ?? 0),
        pricingPending:
          flagged(rule.metadata, pendingKeys) ||
          flagged(version.terms_snapshot, pendingKeys) ||
          componentRows.some((row) => flagged(row.metadata, pendingKeys)),
        components: componentRows.map((row) => toComponent(row, productCode)),
      };
    });

  if (new Set(items.map((item) => item.productCode)).size !== items.length) {
    throw new SaleInputError("Oferta com produto repetido.");
  }

  return {
    offerId: offer.id,
    offerCode: offer.code,
    offerName: offer.name,
    items,
    pricingPending: items.some((item) => item.pricingPending),
  };
}

// ---------------------------------------------------------------------------
// Pessoas cobertas
// ---------------------------------------------------------------------------

export interface HouseholdRow {
  id: string;
  status: string;
  primary_person_id: string | null;
}

export interface HouseholdMemberRow {
  person_id: string;
  relationship: string | null;
  is_primary: boolean | null;
  left_at: string | null;
}

export interface CoveredPerson extends CoverageChoice {
  key: string;
  personId?: string;
  role: MemberRole;
  relationship?: string;
}

/** Quem fica coberto em cada produto, já limitado aos produtos da oferta. */
export function resolveCoverage(
  request: PlanSaleRequest,
  productCodes: readonly ProductCode[],
  household?: { row: HouseholdRow | null; members: HouseholdMemberRow[] },
): CoveredPerson[] {
  const hasFuneral = productCodes.includes("FUNERAL");
  const hasTelemedicine = productCodes.includes("TELEMEDICINE");
  const limit = (person: CoveredPerson): CoveredPerson => ({
    ...person,
    funeral: hasFuneral && person.funeral,
    telemedicine: hasTelemedicine && person.telemedicine,
  });

  if (!request.householdId) {
    return (request.beneficiaries ?? []).map((beneficiary, index) =>
      limit({ key: `pessoa-${index + 1}`, ...beneficiary }),
    );
  }

  const row = household?.row;
  if (!row || row.id !== request.householdId || row.status !== "ACTIVE") {
    throw new SaleInputError("Família não encontrada nesta empresa.", 404);
  }
  const active = (household?.members ?? []).filter((member) => !member.left_at);
  if (active.length === 0) throw new SaleInputError("Família sem pessoas cadastradas.");
  if (active.length > MAX_BENEFICIARIES) throw new SaleInputError("Pessoas demais na família.");

  const toPerson = (member: HouseholdMemberRow, choice: CoverageChoice): CoveredPerson => {
    const person: CoveredPerson = {
      key: member.person_id,
      personId: member.person_id,
      role:
        member.is_primary === true || member.person_id === row.primary_person_id
          ? "PRIMARY_HOLDER"
          : "DEPENDENT",
      funeral: choice.funeral,
      telemedicine: choice.telemedicine,
    };
    if (member.relationship) person.relationship = member.relationship;
    return limit(person);
  };

  if (!request.members) {
    return active.map((member) => toPerson(member, { funeral: true, telemedicine: true }));
  }
  return request.members.map((choice) => {
    const member = active.find((item) => item.person_id === choice.personId);
    if (!member) throw new SaleInputError("Pessoa não pertence a esta família.");
    return toPerson(member, choice);
  });
}

// ---------------------------------------------------------------------------
// Preço
// ---------------------------------------------------------------------------

export interface SaleItemQuote {
  item: CatalogItem;
  people: CoveredPerson[];
  quote: PricingQuote;
}

export interface SaleQuote {
  items: SaleItemQuote[];
  lines: QuoteLine[];
  oneTimeTotalCents: bigint;
  installmentTotalCents: bigint;
  recurringTotalCents: bigint;
  discountTotalCents: bigint;
  grandFirstCycleCents: bigint;
  generatedAt: string;
}

const productLabels: Record<ProductCode, string> = {
  FUNERAL: "o plano funerário",
  TELEMEDICINE: "a telemedicina",
};

function beneficiaryFor(person: CoveredPerson, productCode: ProductCode): BeneficiaryInput {
  const roles: PersonRole[] = [person.role];
  if (productCode === "TELEMEDICINE") roles.push("TELEMEDICINE_BENEFICIARY");
  const beneficiary: BeneficiaryInput = {
    personId: person.key,
    roles,
    billable: true,
    funeralCovered: productCode === "FUNERAL",
    telemedicineCovered: productCode === "TELEMEDICINE",
  };
  if (person.relationship) beneficiary.relationship = person.relationship;
  return beneficiary;
}

/** Calcula o preço de cada produto da oferta só com as pessoas cobertas nele. */
export function buildSaleQuote(
  catalog: Catalog,
  people: readonly CoveredPerson[],
  selectedComponentCodes: readonly string[],
  now = new Date(),
): SaleQuote {
  const known = new Set(catalog.items.flatMap((item) => item.components.map((c) => c.code)));
  if (selectedComponentCodes.some((code) => !known.has(code))) {
    throw new SaleInputError("Opcional inválido para esta oferta.");
  }

  const items = catalog.items.map((item): SaleItemQuote => {
    const covered = people.filter((person) =>
      item.productCode === "FUNERAL" ? person.funeral : person.telemedicine,
    );
    if (covered.length === 0) {
      throw new SaleInputError(
        `Escolha ao menos uma pessoa para ${productLabels[item.productCode]}.`,
      );
    }
    const codes = item.components.map((component) => component.code);
    let quote: PricingQuote;
    try {
      quote = calculateQuote(
        item.components,
        {
          beneficiaries: covered.map((person) => beneficiaryFor(person, item.productCode)),
          selectedComponentCodes: selectedComponentCodes.filter((code) => codes.includes(code)),
        },
        now,
      );
    } catch {
      throw new SaleInputError("Preço do produto mal configurado no catálogo.");
    }
    if (quote.grandFirstCycleCents < 0n || quote.recurringTotalCents < 0n) {
      throw new SaleInputError("Desconto maior que o valor do plano.");
    }
    return { item, people: covered, quote };
  });

  const sum = (pick: (quote: PricingQuote) => bigint) =>
    items.reduce((total, entry) => total + pick(entry.quote), 0n);

  return {
    items,
    lines: items.flatMap((entry) => entry.quote.lines),
    oneTimeTotalCents: sum((quote) => quote.oneTimeTotalCents),
    installmentTotalCents: sum((quote) => quote.installmentTotalCents),
    recurringTotalCents: sum((quote) => quote.recurringTotalCents),
    discountTotalCents: sum((quote) => quote.discountTotalCents),
    grandFirstCycleCents: sum((quote) => quote.grandFirstCycleCents),
    generatedAt: now.toISOString(),
  };
}

/** Converte bigint em string para JSON (centavos sempre como texto). */
export function jsonSafe(value: unknown): unknown {
  if (typeof value === "bigint") return value.toString();
  if (Array.isArray(value)) return value.map(jsonSafe);
  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value as Record<string, unknown>).map(([key, item]) => [key, jsonSafe(item)]),
    );
  }
  return value;
}

function lineView(line: QuoteLine) {
  return {
    componentCode: line.componentCode,
    productCode: line.productCode,
    label: line.label,
    quantity: line.quantity,
    unitAmountCents: line.unitAmountCents.toString(),
    totalAmountCents: line.totalAmountCents.toString(),
    cadence: line.cadence,
    installments: line.installments,
  };
}

/** Resposta da cotação para a tela (sem dados pessoais). */
export function quoteView(catalog: Catalog, quote: SaleQuote) {
  return {
    offer: { id: catalog.offerId, code: catalog.offerCode, name: catalog.offerName },
    pricingPending: catalog.pricingPending,
    lines: quote.lines.map(lineView),
    items: quote.items.map((entry) => ({
      productCode: entry.item.productCode,
      productName: entry.item.productName,
      lives: entry.people.length,
      waitingPeriodDays: entry.item.waitingPeriodDays,
      firstCycleCents: entry.quote.grandFirstCycleCents.toString(),
      recurringCents: entry.quote.recurringTotalCents.toString(),
    })),
    oneTimeTotalCents: quote.oneTimeTotalCents.toString(),
    installmentTotalCents: quote.installmentTotalCents.toString(),
    recurringTotalCents: quote.recurringTotalCents.toString(),
    discountTotalCents: quote.discountTotalCents.toString(),
    grandFirstCycleCents: quote.grandFirstCycleCents.toString(),
  };
}

export interface OrderCommandContext {
  organizationId: string;
  actorProfileId: string;
  correlationId: string;
  requestId: string;
}

/** Entrada de command_create_order: preço e itens montados aqui, nunca pelo navegador. */
export function buildOrderCommand(
  request: PlanSaleRequest,
  catalog: Catalog,
  quote: SaleQuote,
  context: OrderCommandContext,
): Record<string, unknown> {
  if (!request.householdId || request.billingDay === undefined || !request.idempotencyKey) {
    throw new SaleInputError("Venda incompleta.");
  }
  const command: Record<string, unknown> = {
    organizationId: context.organizationId,
    actorProfileId: context.actorProfileId,
    householdId: request.householdId,
    offerId: catalog.offerId,
    billingDay: request.billingDay,
    source: "MANUAL",
    correlationId: context.correlationId,
    idempotencyKey: request.idempotencyKey,
    requestId: context.requestId,
    pricingSnapshot: jsonSafe({
      engineVersion: "1.0",
      generatedAt: quote.generatedAt,
      offerCode: catalog.offerCode,
      pricingPending: catalog.pricingPending,
      selectedComponentCodes: request.selectedComponentCodes,
      items: quote.items.map((entry) => ({
        productCode: entry.item.productCode,
        pricingRuleId: entry.item.pricingRuleId,
        snapshot: entry.quote.snapshot,
      })),
      totals: {
        oneTimeTotalCents: quote.oneTimeTotalCents,
        installmentTotalCents: quote.installmentTotalCents,
        recurringTotalCents: quote.recurringTotalCents,
        discountTotalCents: quote.discountTotalCents,
        grandFirstCycleCents: quote.grandFirstCycleCents,
      },
    }),
    totalFirstCycleCents: quote.grandFirstCycleCents.toString(),
    recurringTotalCents: quote.recurringTotalCents.toString(),
    items: quote.items.map((entry) => ({
      productId: entry.item.productId,
      productVersionId: entry.item.productVersionId,
      pricingRuleId: entry.item.pricingRuleId,
      productCode: entry.item.productCode,
      firstCycleCents: entry.quote.grandFirstCycleCents.toString(),
      recurringCents: entry.quote.recurringTotalCents.toString(),
      pricingSnapshot: jsonSafe({ ...entry.quote.snapshot, lines: entry.quote.lines }),
      members: entry.people.map((person) => {
        if (!person.personId) throw new SaleInputError("Cadastre a família antes de vender.");
        return { personId: person.personId, billable: true };
      }),
    })),
  };
  if (request.sellerId) command.sellerId = request.sellerId;
  if (request.salesIntentId) command.salesIntentId = request.salesIntentId;
  return command;
}

/** Em produção, preço marcado como exemplo/pendente não vende. */
// No projeto compartilhado com a EVA, sem GESTOR_APP_ENV (ou com valor
// desconhecido) conta como produção: só local/development/test/staging liberam
// a venda com preço pendente.
const NON_PRODUCTION_ENVIRONMENTS = ["local", "development", "test", "staging"];

export function assertSellAllowed(appEnv: string | undefined, catalog: Catalog) {
  const environment = (appEnv ?? "").trim().toLowerCase();
  if (!NON_PRODUCTION_ENVIRONMENTS.includes(environment) && catalog.pricingPending) {
    throw new SaleInputError(
      "Preço do plano ainda não aprovado: a venda está bloqueada em produção.",
      409,
    );
  }
}

// ---------------------------------------------------------------------------
// Erros (sem vazar dados do banco)
// ---------------------------------------------------------------------------

const databaseMessages: ReadonlyArray<readonly [string, number, string]> = [
  ["Sales permission required", 403, "Você não tem permissão para registrar vendas nesta empresa."],
  ["Família não encontrada nesta empresa.", 404, "Família não encontrada nesta empresa."],
  [
    "Oferta não encontrada ou inativa nesta empresa.",
    404,
    "Oferta não encontrada ou inativa nesta empresa.",
  ],
  ["Vendedor inválido para esta empresa.", 422, "Vendedor inválido para esta empresa."],
  ["Item não pertence à oferta desta empresa.", 422, "Produto não pertence à oferta escolhida."],
  ["Produto ou preço inativo nesta empresa.", 422, "Produto ou preço inativo nesta empresa."],
  ["Pessoa não pertence a esta família.", 422, "Pessoa não pertence a esta família."],
  ["Pessoa repetida no mesmo produto.", 422, "Pessoa repetida no mesmo produto."],
  ["Pessoas demais no mesmo produto.", 422, "Pessoas demais no mesmo produto."],
  [
    "Cada produto precisa de ao menos uma pessoa coberta.",
    422,
    "Cada produto precisa de ao menos uma pessoa coberta.",
  ],
  ["Dia de vencimento deve ser entre 1 e 28.", 422, "Dia de vencimento deve ser entre 1 e 28."],
  [
    "Chave de idempotência já usada em outra venda.",
    409,
    "Esta venda já foi enviada com outros dados. Recarregue a página e tente de novo.",
  ],
  ["Chave de idempotência inválida.", 422, "Chave de idempotência inválida."],
  [
    "Interesse de venda não encontrado nesta empresa.",
    404,
    "Interesse de venda não encontrado nesta empresa.",
  ],
  ["Empresa da venda não encontrada.", 404, "Empresa não encontrada."],
];

export interface ErrorView {
  status: number;
  code: string;
  message: string;
}

const genericError: ErrorView = {
  status: 500,
  code: "INTERNAL_ERROR",
  message: "Não foi possível concluir a venda agora. Tente de novo em instantes.",
};

export function describeError(error: unknown): ErrorView {
  if (error instanceof SaleInputError) {
    return {
      status: error.status,
      code:
        error.status === 401
          ? "UNAUTHORIZED"
          : error.status === 403
            ? "FORBIDDEN"
            : "REQUEST_ERROR",
      message: error.message,
    };
  }
  if (error instanceof SaleDatabaseError) {
    const match = databaseMessages.find(([text]) => text === error.databaseMessage);
    if (match) {
      return {
        status: match[1],
        code: match[1] === 403 ? "FORBIDDEN" : "REQUEST_ERROR",
        message: match[2],
      };
    }
  }
  return genericError;
}

/** Data de hoje em America/Sao_Paulo (yyyy-mm-dd). */
export function todayInSaoPaulo(now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(now);
  const part = (type: string) => parts.find((item) => item.type === type)?.value ?? "";
  return `${part("year")}-${part("month")}-${part("day")}`;
}
