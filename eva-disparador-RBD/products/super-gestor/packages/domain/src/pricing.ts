import { dueDateFor } from "./financing.js";
import { addMoney, multiplyMoney, percentageOf } from "./money.js";
import type {
  BeneficiaryInput,
  ISODate,
  MoneyCents,
  PricingComponentType,
  ProductCode,
  UUID,
} from "./types.js";

export interface PricingComponent {
  id: UUID;
  code: string;
  productCode: ProductCode;
  label: string;
  type: PricingComponentType;
  amountCents?: MoneyCents;
  basisPoints?: number;
  installments?: number;
  baseComponentCode?: string;
  appliesToRoles?: string[];
  selectedByDefault: boolean;
  required: boolean;
  metadata?: Record<string, unknown>;
}

export interface PricingContext {
  beneficiaries: BeneficiaryInput[];
  selectedComponentCodes: string[];
  quantityOverrides?: Record<string, number>;
}

export interface QuoteLine {
  componentId: UUID;
  componentCode: string;
  productCode: ProductCode;
  label: string;
  quantity: number;
  unitAmountCents: MoneyCents;
  totalAmountCents: MoneyCents;
  cadence: "ONE_TIME" | "INSTALLMENT" | "RECURRING" | "DISCOUNT";
  installments: number;
  metadata: Record<string, unknown>;
}

export interface PricingQuote {
  lines: QuoteLine[];
  oneTimeTotalCents: MoneyCents;
  installmentTotalCents: MoneyCents;
  recurringTotalCents: MoneyCents;
  discountTotalCents: MoneyCents;
  grandFirstCycleCents: MoneyCents;
  snapshot: PricingSnapshot;
}

export interface PricingSnapshot {
  engineVersion: "1.0";
  generatedAt: string;
  beneficiaryCount: number;
  billableCount: number;
  selectedComponentCodes: string[];
  lines: Array<{
    componentCode: string;
    type: PricingComponentType;
    quantity: number;
    unitAmountCents: string;
    totalAmountCents: string;
    installments: number;
  }>;
}

function countApplicable(component: PricingComponent, context: PricingContext): number {
  const override = context.quantityOverrides?.[component.code];
  if (override !== undefined) {
    if (!Number.isSafeInteger(override) || override < 0) {
      throw new Error(`Invalid quantity override for ${component.code}.`);
    }
    return override;
  }

  if (!component.appliesToRoles || component.appliesToRoles.length === 0) {
    return context.beneficiaries.filter((beneficiary) => beneficiary.billable).length;
  }

  return context.beneficiaries.filter(
    (beneficiary) =>
      beneficiary.billable &&
      beneficiary.roles.some((role) => component.appliesToRoles?.includes(role)),
  ).length;
}

function isSelected(component: PricingComponent, context: PricingContext): boolean {
  return (
    component.required ||
    component.selectedByDefault ||
    context.selectedComponentCodes.includes(component.code)
  );
}

export function calculateQuote(
  components: readonly PricingComponent[],
  context: PricingContext,
  now = new Date(),
): PricingQuote {
  const selected = components.filter((component) => isSelected(component, context));
  const baseTotals = new Map<string, MoneyCents>();
  const lines: QuoteLine[] = [];

  for (const component of selected) {
    if (
      component.type === "RECURRING_PERCENTAGE_OF_BASE" ||
      component.type === "DISCOUNT_PERCENTAGE"
    ) {
      continue;
    }

    const amount = component.amountCents ?? 0n;
    const perPerson =
      component.type === "ONE_TIME_PER_PERSON" ||
      component.type === "INSTALLMENT_PER_PERSON" ||
      component.type === "RECURRING_PER_PERSON" ||
      component.type === "ADDON_PER_PERSON";
    const quantity = perPerson ? countApplicable(component, context) : 1;
    const rawTotal = multiplyMoney(amount, quantity);

    const cadence: QuoteLine["cadence"] =
      component.type === "INSTALLMENT_PER_PERSON"
        ? "INSTALLMENT"
        : component.type.startsWith("RECURRING")
          ? "RECURRING"
          : component.type.startsWith("DISCOUNT")
            ? "DISCOUNT"
            : "ONE_TIME";

    const signedTotal = cadence === "DISCOUNT" ? -rawTotal : rawTotal;
    const installments = component.installments ?? 1;

    const line: QuoteLine = {
      componentId: component.id,
      componentCode: component.code,
      productCode: component.productCode,
      label: component.label,
      quantity,
      unitAmountCents: amount,
      totalAmountCents: signedTotal,
      cadence,
      installments,
      metadata: component.metadata ?? {},
    };

    lines.push(line);
    baseTotals.set(component.code, signedTotal);
  }

  for (const component of selected) {
    if (
      component.type !== "RECURRING_PERCENTAGE_OF_BASE" &&
      component.type !== "DISCOUNT_PERCENTAGE"
    ) {
      continue;
    }

    if (!component.baseComponentCode) {
      throw new Error(`${component.code} requires baseComponentCode.`);
    }
    const base = baseTotals.get(component.baseComponentCode);
    if (base === undefined) {
      throw new Error(
        `${component.code} references unavailable base ${component.baseComponentCode}.`,
      );
    }

    const amount = percentageOf(base < 0n ? -base : base, component.basisPoints ?? 0);
    const discount = component.type === "DISCOUNT_PERCENTAGE";
    const total = discount ? -amount : amount;

    lines.push({
      componentId: component.id,
      componentCode: component.code,
      productCode: component.productCode,
      label: component.label,
      quantity: 1,
      unitAmountCents: amount,
      totalAmountCents: total,
      cadence: discount ? "DISCOUNT" : "RECURRING",
      installments: 1,
      metadata: component.metadata ?? {},
    });
    baseTotals.set(component.code, total);
  }

  const oneTimeTotalCents = addMoney(
    lines.filter((line) => line.cadence === "ONE_TIME").map((line) => line.totalAmountCents),
  );
  const installmentTotalCents = addMoney(
    lines.filter((line) => line.cadence === "INSTALLMENT").map((line) => line.totalAmountCents),
  );
  const recurringTotalCents = addMoney(
    lines.filter((line) => line.cadence === "RECURRING").map((line) => line.totalAmountCents),
  );
  const discountTotalCents = addMoney(
    lines.filter((line) => line.cadence === "DISCOUNT").map((line) => line.totalAmountCents),
  );

  const firstInstallment = addMoney(
    lines
      .filter((line) => line.cadence === "INSTALLMENT")
      .map((line) => line.totalAmountCents / BigInt(line.installments)),
  );

  const snapshot: PricingSnapshot = {
    engineVersion: "1.0",
    generatedAt: now.toISOString(),
    beneficiaryCount: context.beneficiaries.length,
    billableCount: context.beneficiaries.filter((beneficiary) => beneficiary.billable).length,
    selectedComponentCodes: selected.map((component) => component.code),
    lines: lines.map((line) => ({
      componentCode: line.componentCode,
      type:
        components.find((component) => component.code === line.componentCode)?.type ??
        "ONE_TIME_FIXED",
      quantity: line.quantity,
      unitAmountCents: line.unitAmountCents.toString(),
      totalAmountCents: line.totalAmountCents.toString(),
      installments: line.installments,
    })),
  };

  return {
    lines,
    oneTimeTotalCents,
    installmentTotalCents,
    recurringTotalCents,
    discountTotalCents,
    grandFirstCycleCents:
      oneTimeTotalCents + firstInstallment + recurringTotalCents + discountTotalCents,
    snapshot,
  };
}

// ---------------------------------------------------------------------------
// Regras de plano versionadas (config/tenants/<slug>/business-rules.json#planRules)
//
// As funções abaixo leem a estrutura `planRules` (schema em
// config/business-rules-v2.schema.json) e montam componentes para o mesmo
// `calculateQuote` acima, sem mudar o resultado dos casos que já existem.
// Campo com PENDENTE_CLIENTE nunca é calculado: a leitura junta todos os
// campos pendentes e falha de uma vez com PendingClientDecisionError.
// ---------------------------------------------------------------------------

/** Marcador de valor que o cliente ainda não respondeu. */
export const PENDING_CLIENT = "PENDENTE_CLIENTE";
/** Rótulo obrigatório dos blocos `example` (só formato e testes, nunca valor do cliente). */
export const EXAMPLE_LABEL = "EXEMPLO_ILUSTRATIVO";
/** Teto da multa de mora em relação de consumo (CDC, art. 52, § 1º): 2%. */
export const CDC_MAX_LATE_FEE_BASIS_POINTS = 200;

export const PLAN_LIFE_ROLES = ["PRIMARY_HOLDER", "SECONDARY_HOLDER", "DEPENDENT"] as const;
export type PlanLifeRole = (typeof PLAN_LIFE_ROLES)[number];

export const DEPENDENT_RELATIONSHIPS = [
  "SPOUSE",
  "PARTNER",
  "CHILD",
  "STEPCHILD",
  "PARENT",
  "PARENT_IN_LAW",
  "GRANDPARENT",
  "GRANDCHILD",
  "SIBLING",
  "NEPHEW_NIECE",
  "SON_DAUGHTER_IN_LAW",
  "OTHER",
] as const;
export type DependentRelationship = (typeof DEPENDENT_RELATIONSHIPS)[number];

export const MAINTENANCE_STARTS = [
  "WITH_FIRST_ADHESION_INSTALLMENT",
  "AFTER_ADHESION_PAID",
] as const;
export type MaintenanceStart = (typeof MAINTENANCE_STARTS)[number];

export const ADJUSTMENT_INDEXES = ["IPCA", "IGPM", "FIXED", "NONE"] as const;
export type AdjustmentIndex = (typeof ADJUSTMENT_INDEXES)[number];

export const ADJUSTABLE_PLAN_ITEMS = [
  "MAINTENANCE",
  "TELEMEDICINE",
  "OPEN_ADHESION_INSTALLMENTS",
] as const;
export type AdjustablePlanItem = (typeof ADJUSTABLE_PLAN_ITEMS)[number];

export const PLAN_COMPONENT_CODES = {
  adhesion: "FUNERAL_ADHESION",
  maintenance: "FUNERAL_MAINTENANCE",
  telemedicine: "TELEMEDICINE_MONTHLY",
  dependentInclusion: "DEPENDENT_INCLUSION_FEE",
} as const;

export class PendingClientDecisionError extends Error {
  readonly paths: readonly string[];

  constructor(paths: readonly string[]) {
    super(`Regras ainda pendentes de resposta do cliente: ${paths.join(", ")}.`);
    this.name = "PendingClientDecisionError";
    this.paths = paths;
  }
}

export interface PlanRuleIssue {
  code:
    | "DUPLICATE_HOLDER"
    | "ADDED_AFTER_START_NOT_DEPENDENT"
    | "RELATIONSHIP_REQUIRED"
    | "RELATIONSHIP_NOT_ACCEPTED"
    | "BIRTH_DATE_REQUIRED"
    | "AGE_ABOVE_LIMIT"
    | "TOO_MANY_DEPENDENTS"
    | "TOO_MANY_TELEMEDICINE_LIVES"
    | "PRIMARY_HOLDER_REQUIRED"
    | "DUPLICATE_PERSON"
    | "TELEMEDICINE_NOT_ELIGIBLE";
  message: string;
  personId?: UUID;
}

export class PlanRuleViolationError extends Error {
  readonly issues: readonly PlanRuleIssue[];

  constructor(issues: readonly PlanRuleIssue[]) {
    super(`Venda fora das regras do plano: ${issues.map((issue) => issue.message).join(" ")}`);
    this.name = "PlanRuleViolationError";
    this.issues = issues;
  }
}

export interface FuneralPricingRules {
  /** Quem paga adesão e manutenção. */
  billedRoles: PlanLifeRole[];
  /** Adesão total por pessoa, dividida em `adhesionInstallments` parcelas. */
  adhesionPerLifeCents: MoneyCents;
  adhesionInstallments: number;
  /** Manutenção mensal em pontos-base sobre o valor total da adesão. */
  maintenanceBasisPoints: number;
  maintenanceStartsAt: MaintenanceStart;
}

export interface TelemedicinePricingRules {
  /** Preço por vida cobrado da família (não é o valor que a EVA cobra da empresa). */
  pricePerLifeCents: MoneyCents;
  eligibleRoles: PlanLifeRole[];
  /** null = sem limite. */
  maxLivesPerContract: number | null;
}

export interface PlanDependentRules {
  acceptedRelationships: DependentRelationship[];
  /** null = sem limite. */
  maxDependents: number | null;
  /** Idade máxima aceita (inclusive). null = sem limite. */
  maxAgeYears: number | null;
  /** Limite por parentesco; vale no lugar de `maxAgeYears` para esse parentesco. */
  maxAgeYearsByRelationship: Partial<Record<DependentRelationship, number>>;
  requiresBirthDate: boolean;
  /** Só é lido quando algum dependente entra depois do início do contrato. */
  inclusionFeeCents: MoneyCents | null;
}

export interface PlanAnnualAdjustmentRules {
  index: AdjustmentIndex;
  /** Só para index FIXED. */
  fixedRateBasisPoints: number | null;
  /** Mês do reajuste (1 a 12) ou aniversário de cada contrato. */
  month: number | "CONTRACT_ANNIVERSARY";
  noticeDays: number;
  appliesTo: AdjustablePlanItem[];
  negativeIndex: "KEEP_PRICE" | "REDUCE_PRICE";
}

export interface PlanLateChargeRules {
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  /** Tolerância sem multa nem juros (não é carência de benefício). */
  graceDays: number;
}

export interface ResolvedPlanPricing {
  funeral: FuneralPricingRules | null;
  telemedicine: TelemedicinePricingRules | null;
  dependentInclusionFeeCents: MoneyCents | null;
}

export interface PlanLifeInput {
  personId: UUID;
  role: PlanLifeRole;
  relationship?: DependentRelationship;
  birthDate?: ISODate;
  /** Sem valor: a vida recebe telemedicina quando o pedido inclui TELEMEDICINE. */
  telemedicine?: boolean;
  /** Dependente incluído depois do início do contrato (paga a taxa de inclusão). */
  addedAfterStart?: boolean;
}

export interface PlanQuoteInput {
  products: readonly ProductCode[];
  lives: readonly PlanLifeInput[];
  /** Data (AAAA-MM-DD) usada para calcular a idade dos dependentes. */
  referenceDate: ISODate;
  /** Dependentes que o contrato já tem (inclusão depois da venda). */
  existingDependents?: number;
  /** Vidas de telemedicina que o contrato já tem (inclusão depois da venda). */
  existingTelemedicineLives?: number;
}

export interface PlanLifeCounts {
  adhesionLives: number;
  telemedicineLives: number;
  inclusionFeeLives: number;
}

export interface PlanQuoteSummary {
  adhesionTotalCents: MoneyCents;
  adhesionInstallments: number;
  /** Parcela regular da adesão (a sobra da divisão vai para a última). */
  adhesionInstallmentCents: MoneyCents;
  adhesionLastInstallmentCents: MoneyCents;
  maintenanceMonthlyCents: MoneyCents;
  telemedicineMonthlyCents: MoneyCents;
  oneTimeCents: MoneyCents;
  /** 1º ciclo: parcela da adesão + manutenção (se já começou) + telemedicina + taxas únicas. */
  firstCycleCents: MoneyCents;
  /** Mensalidade enquanto a adesão está sendo paga. */
  monthlyDuringAdhesionCents: MoneyCents;
  /** Mensalidade depois de quitar a adesão. */
  monthlyAfterAdhesionCents: MoneyCents;
  maintenanceStartsAt: MaintenanceStart | null;
}

export interface PlanQuote {
  products: ProductCode[];
  pricing: ResolvedPlanPricing;
  counts: PlanLifeCounts;
  /**
   * Linhas do motor de preço. O `grandFirstCycleCents` já vem igual a
   * `summary.firstCycleCents` (respeita maintenance.startsAt).
   */
  quote: PricingQuote;
  /** Valores a cobrar: use `summary.firstCycleCents` para o 1º ciclo. */
  summary: PlanQuoteSummary;
}

type Parser<T> = (value: unknown, path: string) => T;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Campos que nunca entram no cálculo: exemplos, sugestões e anotações. */
const NON_RULE_KEYS = new Set(["example", "suggestion", "notes", "questions"]);

/** Caminhos de todos os campos com PENDENTE_CLIENTE (ignora exemplos e sugestões). */
export function listPendingClientFields(value: unknown, path = "planRules"): string[] {
  if (value === PENDING_CLIENT) return [path];
  if (Array.isArray(value)) {
    return value.flatMap((item, index) => listPendingClientFields(item, `${path}[${index}]`));
  }
  if (!isRecord(value)) return [];
  return Object.entries(value).flatMap(([key, child]) =>
    NON_RULE_KEYS.has(key) ? [] : listPendingClientFields(child, `${path}.${key}`),
  );
}

class RuleReader {
  private readonly pending: string[] = [];

  constructor(
    private readonly root: unknown,
    private readonly rootPath = "planRules",
  ) {}

  read<T>(relativePath: string, parse: Parser<T>): T | undefined {
    const path = `${this.rootPath}.${relativePath}`;
    let current: unknown = this.root;
    for (const key of relativePath.split(".")) {
      current = isRecord(current) ? current[key] : undefined;
    }
    if (current === PENDING_CLIENT) {
      this.pending.push(path);
      return undefined;
    }
    return parse(current, path);
  }

  /** Falha com todos os campos pendentes encontrados até aqui. */
  done(): void {
    if (this.pending.length > 0) throw new PendingClientDecisionError([...this.pending]);
  }
}

function resolved<T>(value: T | undefined, path: string): T {
  if (value === undefined) throw new Error(`${path}: regra não resolvida.`);
  return value;
}

function invalid(path: string, expected: string): Error {
  return new Error(`${path}: esperado ${expected}.`);
}

const asBoolean: Parser<boolean> = (value, path) => {
  if (typeof value !== "boolean") throw invalid(path, "true ou false");
  return value;
};

function asInteger(min: number, max: number): Parser<number> {
  return (value, path) => {
    if (typeof value !== "number" || !Number.isSafeInteger(value) || value < min || value > max) {
      throw invalid(path, `inteiro entre ${min} e ${max}`);
    }
    return value;
  };
}

function asNullable<T>(parse: Parser<T>): Parser<T | null> {
  return (value, path) => (value === null ? null : parse(value, path));
}

const asCents: Parser<MoneyCents> = (value, path) =>
  BigInt(asInteger(0, Number.MAX_SAFE_INTEGER)(value, path));

function asEnum<T extends string>(values: readonly T[]): Parser<T> {
  return (value, path) => {
    if (typeof value !== "string" || !(values as readonly string[]).includes(value)) {
      throw invalid(path, `um de ${values.join(", ")}`);
    }
    return value as T;
  };
}

function asEnumList<T extends string>(values: readonly T[]): Parser<T[]> {
  const item = asEnum(values);
  return (value, path) => {
    if (!Array.isArray(value) || value.length === 0) throw invalid(path, "lista não vazia");
    const list = value.map((entry, index) => item(entry, `${path}[${index}]`));
    if (new Set(list).size !== list.length) throw invalid(path, "lista sem repetidos");
    return list;
  };
}

/**
 * Limite de idade por parentesco. Cada parentesco pode estar PENDENTE_CLIENTE
 * sozinho; nesse caso ele entra na mesma lista de pendências do RuleReader.
 */
function readAgeLimits(
  reader: RuleReader,
  relativePath: string,
): Partial<Record<DependentRelationship, number>> | undefined {
  const raw = reader.read<Record<string, unknown>>(relativePath, (value, path) => {
    if (value === undefined) return {};
    if (!isRecord(value)) throw invalid(path, "objeto { PARENTESCO: idade }");
    return value;
  });
  if (raw === undefined) return undefined;
  const relationship = asEnum(DEPENDENT_RELATIONSHIPS);
  const age = asInteger(0, 130);
  const limits: Partial<Record<DependentRelationship, number>> = {};
  for (const key of Object.keys(raw)) {
    const code = relationship(key, `planRules.${relativePath}.${key}`);
    const limit = reader.read(`${relativePath}.${key}`, age);
    if (limit !== undefined) limits[code] = limit;
  }
  return limits;
}

function readFuneralPricing(reader: RuleReader): () => FuneralPricingRules {
  const primaryHolder = reader.read("pricing.billedPeople.primaryHolder", asBoolean);
  const secondaryHolder = reader.read("pricing.billedPeople.secondaryHolder", asBoolean);
  const dependents = reader.read("pricing.billedPeople.dependents", asBoolean);
  const perLife = reader.read("pricing.adhesion.perLifeCents", asCents);
  const installments = reader.read("pricing.adhesion.installments", asInteger(1, 120));
  const basisPoints = reader.read("pricing.maintenance.basisPoints", asInteger(0, 10_000));
  // Hoje só existe uma base: o valor total da adesão (frente do termo de adesão).
  reader.read("pricing.maintenance.base", asEnum(["ADHESION_TOTAL"] as const));
  const startsAt = reader.read("pricing.maintenance.startsAt", asEnum(MAINTENANCE_STARTS));

  return () => {
    const billed: Array<[PlanLifeRole, boolean | undefined]> = [
      ["PRIMARY_HOLDER", primaryHolder],
      ["SECONDARY_HOLDER", secondaryHolder],
      ["DEPENDENT", dependents],
    ];
    return {
      billedRoles: billed
        .filter(([role, value]) => resolved(value, `planRules.pricing.billedPeople.${role}`))
        .map(([role]) => role),
      adhesionPerLifeCents: resolved(perLife, "planRules.pricing.adhesion.perLifeCents"),
      adhesionInstallments: resolved(installments, "planRules.pricing.adhesion.installments"),
      maintenanceBasisPoints: resolved(basisPoints, "planRules.pricing.maintenance.basisPoints"),
      maintenanceStartsAt: resolved(startsAt, "planRules.pricing.maintenance.startsAt"),
    };
  };
}

function readTelemedicinePricing(reader: RuleReader): () => TelemedicinePricingRules {
  const price = reader.read("pricing.telemedicine.customerPricePerLifeCents", asCents);
  const roles = reader.read("pricing.telemedicine.eligibleRoles", asEnumList(PLAN_LIFE_ROLES));
  const maxLives = reader.read(
    "pricing.telemedicine.maxLivesPerContract",
    asNullable(asInteger(1, 10_000)),
  );
  return () => ({
    pricePerLifeCents: resolved(price, "planRules.pricing.telemedicine.customerPricePerLifeCents"),
    eligibleRoles: resolved(roles, "planRules.pricing.telemedicine.eligibleRoles"),
    maxLivesPerContract: resolved(maxLives, "planRules.pricing.telemedicine.maxLivesPerContract"),
  });
}

function readDependentRules(
  reader: RuleReader,
  needsInclusionFee: boolean,
): () => PlanDependentRules {
  const accepted = reader.read(
    "dependents.acceptedRelationships",
    asEnumList(DEPENDENT_RELATIONSHIPS),
  );
  const maxDependents = reader.read("dependents.maxDependents", asNullable(asInteger(0, 1_000)));
  const maxAge = reader.read("dependents.maxAgeYears", asNullable(asInteger(0, 130)));
  const ageByRelationship = readAgeLimits(reader, "dependents.maxAgeYearsByRelationship");
  const requiresBirthDate = reader.read("dependents.requiresBirthDate", asBoolean);
  const inclusionFee = needsInclusionFee
    ? reader.read("dependents.inclusionFeeCents", asCents)
    : null;
  return () => ({
    acceptedRelationships: resolved(accepted, "planRules.dependents.acceptedRelationships"),
    maxDependents: resolved(maxDependents, "planRules.dependents.maxDependents"),
    maxAgeYears: resolved(maxAge, "planRules.dependents.maxAgeYears"),
    maxAgeYearsByRelationship: resolved(
      ageByRelationship,
      "planRules.dependents.maxAgeYearsByRelationship",
    ),
    requiresBirthDate: resolved(requiresBirthDate, "planRules.dependents.requiresBirthDate"),
    inclusionFeeCents: resolved(inclusionFee, "planRules.dependents.inclusionFeeCents"),
  });
}

/** Lê o preço do plano funerário (adesão, manutenção e quem paga). */
export function resolveFuneralPricingRules(planRules: unknown): FuneralPricingRules {
  const reader = new RuleReader(planRules);
  const build = readFuneralPricing(reader);
  reader.done();
  return build();
}

/** Lê o preço da telemedicina por vida cobrado da família. */
export function resolveTelemedicinePricingRules(planRules: unknown): TelemedicinePricingRules {
  const reader = new RuleReader(planRules);
  const build = readTelemedicinePricing(reader);
  reader.done();
  return build();
}

/** Lê as regras de dependentes (parentesco, idade, quantidade e taxa de inclusão). */
export function resolvePlanDependentRules(planRules: unknown): PlanDependentRules {
  const reader = new RuleReader(planRules);
  const build = readDependentRules(reader, true);
  reader.done();
  return build();
}

/** Lê o reajuste anual (índice, mês, aviso e o que é reajustado). */
export function resolveAnnualAdjustmentRules(planRules: unknown): PlanAnnualAdjustmentRules {
  const reader = new RuleReader(planRules);
  const index = reader.read("annualAdjustment.index", asEnum(ADJUSTMENT_INDEXES));
  const fixedRate = reader.read(
    "annualAdjustment.fixedRateBasisPoints",
    asNullable(asInteger(0, 10_000)),
  );
  const month = reader.read("annualAdjustment.month", (value, path) =>
    value === "CONTRACT_ANNIVERSARY" ? value : asInteger(1, 12)(value, path),
  );
  const noticeDays = reader.read("annualAdjustment.noticeDays", asInteger(0, 365));
  const appliesTo = reader.read("annualAdjustment.appliesTo", asEnumList(ADJUSTABLE_PLAN_ITEMS));
  const negativeIndex = reader.read(
    "annualAdjustment.negativeIndex",
    asEnum(["KEEP_PRICE", "REDUCE_PRICE"] as const),
  );
  reader.done();

  const rules: PlanAnnualAdjustmentRules = {
    index: resolved(index, "planRules.annualAdjustment.index"),
    fixedRateBasisPoints: resolved(fixedRate, "planRules.annualAdjustment.fixedRateBasisPoints"),
    month: resolved(month, "planRules.annualAdjustment.month"),
    noticeDays: resolved(noticeDays, "planRules.annualAdjustment.noticeDays"),
    appliesTo: resolved(appliesTo, "planRules.annualAdjustment.appliesTo"),
    negativeIndex: resolved(negativeIndex, "planRules.annualAdjustment.negativeIndex"),
  };
  if (rules.index === "FIXED" && rules.fixedRateBasisPoints === null) {
    throw new Error(
      "planRules.annualAdjustment.fixedRateBasisPoints: obrigatório com index FIXED.",
    );
  }
  return rules;
}

/** Lê multa, juros de mora e tolerância do plano, com o teto de 2% do CDC. */
export function resolvePlanLateChargeRules(planRules: unknown): PlanLateChargeRules {
  const reader = new RuleReader(planRules);
  const lateFee = reader.read("lateCharges.lateFeeBasisPoints", (value, path) => {
    const fee = asInteger(0, 10_000)(value, path);
    if (fee > CDC_MAX_LATE_FEE_BASIS_POINTS) {
      throw new Error(
        `${path}: multa de ${fee / 100}% passa do teto de 2% do CDC (art. 52, § 1º).`,
      );
    }
    return fee;
  });
  const interest = reader.read("lateCharges.lateInterestMonthlyBasisPoints", asInteger(0, 2_000));
  const graceDays = reader.read("lateCharges.graceDays", asInteger(0, 90));
  reader.done();
  return {
    lateFeeBasisPoints: resolved(lateFee, "planRules.lateCharges.lateFeeBasisPoints"),
    lateInterestMonthlyBasisPoints: resolved(
      interest,
      "planRules.lateCharges.lateInterestMonthlyBasisPoints",
    ),
    graceDays: resolved(graceDays, "planRules.lateCharges.graceDays"),
  };
}

/**
 * Componentes de preço do plano para `calculateQuote`. As quantidades vêm de
 * `countPlanLives` (via `quantityOverrides`), porque quem paga a adesão e quem
 * tem telemedicina são regras diferentes para a mesma pessoa.
 */
export function buildPlanPricingComponents(pricing: ResolvedPlanPricing): PricingComponent[] {
  const components: PricingComponent[] = [];
  const metadata = { source: "planRules" };
  if (pricing.funeral) {
    components.push(
      {
        id: `planRules:${PLAN_COMPONENT_CODES.adhesion}`,
        code: PLAN_COMPONENT_CODES.adhesion,
        productCode: "FUNERAL",
        label: "Adesão por vida",
        type: "INSTALLMENT_PER_PERSON",
        amountCents: pricing.funeral.adhesionPerLifeCents,
        installments: pricing.funeral.adhesionInstallments,
        appliesToRoles: [...pricing.funeral.billedRoles],
        selectedByDefault: true,
        required: true,
        metadata,
      },
      {
        id: `planRules:${PLAN_COMPONENT_CODES.maintenance}`,
        code: PLAN_COMPONENT_CODES.maintenance,
        productCode: "FUNERAL",
        label: "Manutenção complementar",
        type: "RECURRING_PERCENTAGE_OF_BASE",
        basisPoints: pricing.funeral.maintenanceBasisPoints,
        baseComponentCode: PLAN_COMPONENT_CODES.adhesion,
        selectedByDefault: true,
        required: true,
        metadata: { ...metadata, startsAt: pricing.funeral.maintenanceStartsAt },
      },
    );
  }
  if (pricing.telemedicine) {
    components.push({
      id: `planRules:${PLAN_COMPONENT_CODES.telemedicine}`,
      code: PLAN_COMPONENT_CODES.telemedicine,
      productCode: "TELEMEDICINE",
      label: "Telemedicina por vida",
      type: "RECURRING_PER_PERSON",
      amountCents: pricing.telemedicine.pricePerLifeCents,
      appliesToRoles: [...pricing.telemedicine.eligibleRoles],
      selectedByDefault: true,
      required: true,
      metadata,
    });
  }
  if (pricing.dependentInclusionFeeCents !== null) {
    components.push({
      id: `planRules:${PLAN_COMPONENT_CODES.dependentInclusion}`,
      code: PLAN_COMPONENT_CODES.dependentInclusion,
      productCode: pricing.funeral ? "FUNERAL" : "TELEMEDICINE",
      label: "Inclusão de dependente",
      type: "ONE_TIME_PER_PERSON",
      amountCents: pricing.dependentInclusionFeeCents,
      appliesToRoles: ["DEPENDENT"],
      selectedByDefault: true,
      required: true,
      metadata,
    });
  }
  return components;
}

function parseIsoDate(value: string, label: string): [number, number, number] {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (!match) throw new Error(`${label}: data deve estar no formato AAAA-MM-DD.`);
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const date = new Date(Date.UTC(year, month - 1, day));
  if (date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) {
    throw new Error(`${label}: data inexistente.`);
  }
  return [year, month, day];
}

function ageInYears(birthDate: ISODate, referenceDate: ISODate): number {
  const [birthYear, birthMonth, birthDay] = parseIsoDate(birthDate, "birthDate");
  const [year, month, day] = parseIsoDate(referenceDate, "referenceDate");
  const hadBirthday = month > birthMonth || (month === birthMonth && day >= birthDay);
  return year - birthYear - (hadBirthday ? 0 : 1);
}

function telemedicineLivesOf(
  lives: readonly PlanLifeInput[],
  telemedicine: TelemedicinePricingRules,
): number {
  return lives.filter(
    (life) => life.telemedicine !== false && telemedicine.eligibleRoles.includes(life.role),
  ).length;
}

/** Confere titulares, dependentes e limite de vidas da telemedicina. */
export function validatePlanLives(
  input: PlanQuoteInput,
  dependents: PlanDependentRules | null,
  telemedicine: TelemedicinePricingRules | null,
): PlanRuleIssue[] {
  const issues: PlanRuleIssue[] = [];
  // Pedido só com vidas incluídas depois (inclusão posterior) não precisa de titular.
  const laterInclusion =
    input.lives.length > 0 && input.lives.every((life) => life.addedAfterStart === true);
  if (!laterInclusion && !input.lives.some((life) => life.role === "PRIMARY_HOLDER")) {
    issues.push({ code: "PRIMARY_HOLDER_REQUIRED", message: "Contrato novo sem titular." });
  }
  const seen = new Set<UUID>();
  for (const life of input.lives) {
    if (seen.has(life.personId)) {
      issues.push({
        code: "DUPLICATE_PERSON",
        message: "A mesma pessoa aparece mais de uma vez no pedido.",
        personId: life.personId,
      });
    }
    seen.add(life.personId);
    if (
      life.telemedicine === true &&
      (telemedicine === null || !telemedicine.eligibleRoles.includes(life.role))
    ) {
      issues.push({
        code: "TELEMEDICINE_NOT_ELIGIBLE",
        message:
          telemedicine === null
            ? "Telemedicina pedida para a vida, mas o pedido não inclui TELEMEDICINE."
            : `Telemedicina pedida para ${life.role}, que não tem direito a ela no plano.`,
        personId: life.personId,
      });
    }
  }
  for (const role of ["PRIMARY_HOLDER", "SECONDARY_HOLDER"] as const) {
    if (input.lives.filter((life) => life.role === role).length > 1) {
      issues.push({ code: "DUPLICATE_HOLDER", message: `Mais de um ${role} no mesmo contrato.` });
    }
  }
  for (const life of input.lives) {
    if (life.addedAfterStart === true && life.role !== "DEPENDENT") {
      issues.push({
        code: "ADDED_AFTER_START_NOT_DEPENDENT",
        message: "Só dependente pode ser incluído depois do início do contrato.",
        personId: life.personId,
      });
    }
  }

  const dependentLives = input.lives.filter((life) => life.role === "DEPENDENT");
  if (dependents) {
    for (const life of dependentLives) {
      if (!life.relationship) {
        issues.push({
          code: "RELATIONSHIP_REQUIRED",
          message: "Dependente sem parentesco.",
          personId: life.personId,
        });
      } else if (!dependents.acceptedRelationships.includes(life.relationship)) {
        issues.push({
          code: "RELATIONSHIP_NOT_ACCEPTED",
          message: `Parentesco ${life.relationship} não é aceito no plano.`,
          personId: life.personId,
        });
      }
      if (!life.birthDate) {
        if (dependents.requiresBirthDate) {
          issues.push({
            code: "BIRTH_DATE_REQUIRED",
            message: "Dependente sem data de nascimento.",
            personId: life.personId,
          });
        }
        continue;
      }
      const byRelationship = life.relationship
        ? dependents.maxAgeYearsByRelationship[life.relationship]
        : undefined;
      const limit = byRelationship ?? dependents.maxAgeYears;
      const age = ageInYears(life.birthDate, input.referenceDate);
      if (limit !== null && age > limit) {
        issues.push({
          code: "AGE_ABOVE_LIMIT",
          message: `Dependente com ${age} anos passa do limite de ${limit} anos.`,
          personId: life.personId,
        });
      }
    }
    const totalDependents = dependentLives.length + (input.existingDependents ?? 0);
    if (dependents.maxDependents !== null && totalDependents > dependents.maxDependents) {
      issues.push({
        code: "TOO_MANY_DEPENDENTS",
        message: `${totalDependents} dependentes passam do limite de ${dependents.maxDependents}.`,
      });
    }
  }

  if (telemedicine && telemedicine.maxLivesPerContract !== null) {
    const lives =
      telemedicineLivesOf(input.lives, telemedicine) + (input.existingTelemedicineLives ?? 0);
    if (lives > telemedicine.maxLivesPerContract) {
      issues.push({
        code: "TOO_MANY_TELEMEDICINE_LIVES",
        message: `${lives} vidas de telemedicina passam do limite de ${telemedicine.maxLivesPerContract}.`,
      });
    }
  }
  return issues;
}

/** Quantas vidas pagam adesão, quantas têm telemedicina e quantas pagam inclusão. */
export function countPlanLives(
  pricing: ResolvedPlanPricing,
  lives: readonly PlanLifeInput[],
): PlanLifeCounts {
  const funeral = pricing.funeral;
  return {
    adhesionLives: funeral
      ? lives.filter((life) => funeral.billedRoles.includes(life.role)).length
      : 0,
    telemedicineLives: pricing.telemedicine ? telemedicineLivesOf(lives, pricing.telemedicine) : 0,
    inclusionFeeLives:
      pricing.dependentInclusionFeeCents === null
        ? 0
        : lives.filter((life) => life.role === "DEPENDENT" && life.addedAfterStart === true).length,
  };
}

function lineTotal(quote: PricingQuote, code: string): MoneyCents {
  return addMoney(
    quote.lines.filter((line) => line.componentCode === code).map((line) => line.totalAmountCents),
  );
}

/** Ciclos do plano a partir da cotação: 1º ciclo, durante e depois da adesão. */
export function summarizePlanQuote(
  quote: PricingQuote,
  maintenanceStartsAt: MaintenanceStart | null,
): PlanQuoteSummary {
  const adhesionLine = quote.lines.find(
    (line) => line.componentCode === PLAN_COMPONENT_CODES.adhesion,
  );
  const installments = adhesionLine?.installments ?? 0;
  const adhesionTotal = adhesionLine?.totalAmountCents ?? 0n;
  // Mesma divisão do calculateQuote: a parcela regular é arredondada para baixo.
  const installment = installments > 0 ? adhesionTotal / BigInt(installments) : 0n;
  const lastInstallment =
    installments > 0 ? adhesionTotal - installment * BigInt(installments - 1) : 0n;
  const maintenance = lineTotal(quote, PLAN_COMPONENT_CODES.maintenance);
  const telemedicine = lineTotal(quote, PLAN_COMPONENT_CODES.telemedicine);
  const maintenanceDuringAdhesion =
    maintenanceStartsAt === "AFTER_ADHESION_PAID" ? 0n : maintenance;
  const monthlyAfter = maintenance + telemedicine;
  const monthlyDuring =
    installments > 0 ? installment + maintenanceDuringAdhesion + telemedicine : monthlyAfter;
  return {
    adhesionTotalCents: adhesionTotal,
    adhesionInstallments: installments,
    adhesionInstallmentCents: installment,
    adhesionLastInstallmentCents: lastInstallment,
    maintenanceMonthlyCents: maintenance,
    telemedicineMonthlyCents: telemedicine,
    oneTimeCents: quote.oneTimeTotalCents,
    firstCycleCents: monthlyDuring + quote.oneTimeTotalCents,
    monthlyDuringAdhesionCents: monthlyDuring,
    monthlyAfterAdhesionCents: monthlyAfter,
    maintenanceStartsAt,
  };
}

/**
 * Cotação do plano a partir de `planRules`. Lê só o que o pedido usa
 * (funeral, telemedicina, dependentes) e falha com a lista completa de
 * campos PENDENTE_CLIENTE ou com as regras de dependentes violadas.
 */
export function calculatePlanQuote(
  planRules: unknown,
  input: PlanQuoteInput,
  now = new Date(),
): PlanQuote {
  const products = [...new Set(input.products)];
  if (products.length === 0) throw new Error("Escolha ao menos um produto.");

  const hasDependents = input.lives.some((life) => life.role === "DEPENDENT");
  const needsInclusionFee = input.lives.some(
    (life) => life.role === "DEPENDENT" && life.addedAfterStart === true,
  );

  const reader = new RuleReader(planRules);
  const funeral = products.includes("FUNERAL") ? readFuneralPricing(reader) : null;
  const telemedicine = products.includes("TELEMEDICINE") ? readTelemedicinePricing(reader) : null;
  const dependents = hasDependents ? readDependentRules(reader, needsInclusionFee) : null;
  reader.done();

  const dependentRules = dependents ? dependents() : null;
  const pricing: ResolvedPlanPricing = {
    funeral: funeral ? funeral() : null,
    telemedicine: telemedicine ? telemedicine() : null,
    dependentInclusionFeeCents: dependentRules?.inclusionFeeCents ?? null,
  };

  const issues = validatePlanLives(input, dependentRules, pricing.telemedicine);
  if (issues.length > 0) throw new PlanRuleViolationError(issues);

  const counts = countPlanLives(pricing, input.lives);
  const rawQuote = calculateQuote(
    buildPlanPricingComponents(pricing),
    {
      beneficiaries: input.lives.map((life) => ({
        personId: life.personId,
        roles: [life.role],
        relationship: life.relationship,
        billable: pricing.funeral?.billedRoles.includes(life.role) ?? false,
        funeralCovered: pricing.funeral !== null,
        telemedicineCovered:
          pricing.telemedicine !== null &&
          life.telemedicine !== false &&
          pricing.telemedicine.eligibleRoles.includes(life.role),
      })),
      selectedComponentCodes: [],
      quantityOverrides: {
        [PLAN_COMPONENT_CODES.adhesion]: counts.adhesionLives,
        [PLAN_COMPONENT_CODES.telemedicine]: counts.telemedicineLives,
        [PLAN_COMPONENT_CODES.dependentInclusion]: counts.inclusionFeeLives,
      },
    },
    now,
  );

  const summary = summarizePlanQuote(rawQuote, pricing.funeral?.maintenanceStartsAt ?? null);
  // calculateQuote não conhece maintenance.startsAt; o 1º ciclo vale o do resumo.
  const quote: PricingQuote = { ...rawQuote, grandFirstCycleCents: summary.firstCycleCents };
  return { products, pricing, counts, quote, summary };
}

/**
 * Taxa do reajuste em pontos-base. Para IPCA e IGP-M, informe o índice
 * acumulado em 12 meses (pode ser negativo; com KEEP_PRICE o preço não cai).
 */
export function annualAdjustmentRateBasisPoints(
  rules: PlanAnnualAdjustmentRules,
  indexRateBasisPoints?: number,
): number {
  if (rules.index === "NONE") return 0;
  if (rules.index === "FIXED") {
    if (rules.fixedRateBasisPoints === null) {
      throw new Error("Reajuste FIXED sem fixedRateBasisPoints.");
    }
    return rules.fixedRateBasisPoints;
  }
  if (
    indexRateBasisPoints === undefined ||
    !Number.isSafeInteger(indexRateBasisPoints) ||
    indexRateBasisPoints <= -10_000
  ) {
    throw new Error(`Informe o ${rules.index} acumulado em 12 meses, em pontos-base inteiros.`);
  }
  if (indexRateBasisPoints < 0 && rules.negativeIndex === "KEEP_PRICE") return 0;
  return indexRateBasisPoints;
}

/** Aplica o reajuste a um valor (arredondamento meio-para-cima, em centavos). */
export function applyAnnualAdjustment(
  amountCents: MoneyCents,
  rateBasisPoints: number,
): MoneyCents {
  if (!Number.isSafeInteger(rateBasisPoints) || rateBasisPoints <= -10_000) {
    throw new Error("Taxa de reajuste inválida.");
  }
  if (amountCents < 0n) throw new Error("Valor a reajustar não pode ser negativo.");
  return rateBasisPoints >= 0
    ? amountCents + percentageOf(amountCents, rateBasisPoints)
    : amountCents - percentageOf(amountCents, -rateBasisPoints);
}

/**
 * Data do primeiro reajuste de um contrato. Nunca antes de 12 meses
 * (Lei 10.192/2001, art. 2º, § 1º): no aniversário do contrato ou no primeiro
 * mês configurado a partir dele.
 */
export function firstAnnualAdjustmentDate(
  contractStartDate: ISODate,
  rules: Pick<PlanAnnualAdjustmentRules, "month">,
): ISODate {
  parseIsoDate(contractStartDate, "contractStartDate");
  const anniversary = dueDateFor(contractStartDate, "MONTHLY", 12);
  if (rules.month === "CONTRACT_ANNIVERSARY") return anniversary;
  const [year, month] = parseIsoDate(anniversary, "anniversary");
  if (month === rules.month) return anniversary;
  const targetYear = rules.month > month ? year : year + 1;
  return `${targetYear}-${String(rules.month).padStart(2, "0")}-01`;
}

/** Último dia para avisar o cliente do reajuste. */
export function annualAdjustmentNoticeDate(
  adjustmentDate: ISODate,
  rules: Pick<PlanAnnualAdjustmentRules, "noticeDays">,
): ISODate {
  parseIsoDate(adjustmentDate, "adjustmentDate");
  return dueDateFor(adjustmentDate, "DAILY", -rules.noticeDays);
}
