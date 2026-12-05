import { gestorFunction } from "./edge-functions";
import { supabase } from "./supabase";
import { createManualCustomerFamily } from "./customer-commands";

/**
 * Cliente da Edge Function `plan-sale` (venda do plano funerário e de
 * telemedicina, Cruzeiro Life). A tela manda só escolhas; o preço é sempre
 * calculado no servidor. No modo demonstração a tela de contratação continua
 * com o cálculo local e não chama nada daqui.
 */
export type PlanOfferCode = "FUNERAL_ONLY" | "TELEMEDICINE_ONLY" | "COMBO";
export type PlanProductCode = "FUNERAL" | "TELEMEDICINE";

export interface PlanSaleCoverage {
  funeral: boolean;
  telemedicine: boolean;
}

export interface PlanSaleDraftBeneficiary extends PlanSaleCoverage {
  role: "PRIMARY_HOLDER" | "DEPENDENT";
}

export interface PlanSaleMember extends PlanSaleCoverage {
  personId: string;
}

export interface PlanSaleQuoteLine {
  componentCode: string;
  productCode: PlanProductCode;
  label: string;
  quantity: number;
  unitAmountCents: bigint;
  totalAmountCents: bigint;
  cadence: string;
  installments: number;
}

export interface PlanSaleQuoteItem {
  productCode: PlanProductCode;
  productName: string;
  lives: number;
  waitingPeriodDays: number;
  firstCycleCents: bigint;
  recurringCents: bigint;
}

export interface PlanSaleQuote {
  organizationId: string;
  offer: { id: string; code: string; name: string };
  pricingPending: boolean;
  lines: PlanSaleQuoteLine[];
  items: PlanSaleQuoteItem[];
  recurringTotalCents: bigint;
  grandFirstCycleCents: bigint;
}

export interface PlanSaleSubscription {
  id: string;
  contractNumber: string;
  productCode: PlanProductCode;
  waitingPeriodDays: number;
  waitingPeriodEndsAt: string;
  members: number;
}

export interface PlanSaleOrder {
  id: string;
  number: string;
  status: string;
  duplicate: boolean;
  subscriptions: PlanSaleSubscription[];
}

export interface PlanSaleResult {
  quote: PlanSaleQuote;
  order: PlanSaleOrder;
}

export const PLAN_SALE_GENERIC_ERROR =
  "Não foi possível concluir a venda agora. Tente de novo em instantes.";

type Row = Record<string, unknown>;

function asRow(value: unknown): Row {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Row) : {};
}

function text(value: unknown): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint" || typeof value === "boolean") {
    return String(value);
  }
  return "";
}

function cents(value: unknown): bigint {
  const raw = text(value);
  return /^-?\d+$/.test(raw) ? BigInt(raw) : 0n;
}

function int(value: unknown): number {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? Math.trunc(parsed) : 0;
}

function productCode(value: unknown): PlanProductCode {
  return value === "TELEMEDICINE" ? "TELEMEDICINE" : "FUNERAL";
}

function list(value: unknown): Row[] {
  return Array.isArray(value) ? value.map(asRow) : [];
}

export function parsePlanSaleQuote(raw: unknown): PlanSaleQuote {
  const row = asRow(raw);
  const offer = asRow(row.offer);
  return {
    organizationId: text(row.organizationId),
    offer: { id: text(offer.id), code: text(offer.code), name: text(offer.name) },
    pricingPending: row.pricingPending === true,
    lines: list(row.lines).map((line) => ({
      componentCode: text(line.componentCode),
      productCode: productCode(line.productCode),
      label: text(line.label),
      quantity: int(line.quantity),
      unitAmountCents: cents(line.unitAmountCents),
      totalAmountCents: cents(line.totalAmountCents),
      cadence: text(line.cadence),
      installments: int(line.installments),
    })),
    items: list(row.items).map((item) => ({
      productCode: productCode(item.productCode),
      productName: text(item.productName),
      lives: int(item.lives),
      waitingPeriodDays: int(item.waitingPeriodDays),
      firstCycleCents: cents(item.firstCycleCents),
      recurringCents: cents(item.recurringCents),
    })),
    recurringTotalCents: cents(row.recurringTotalCents),
    grandFirstCycleCents: cents(row.grandFirstCycleCents),
  };
}

export function parsePlanSaleOrder(raw: unknown): PlanSaleOrder {
  const row = asRow(raw);
  return {
    id: text(row.id),
    number: text(row.number),
    status: text(row.status),
    duplicate: row.duplicate === true,
    subscriptions: list(row.subscriptions).map((item) => ({
      id: text(item.id),
      contractNumber: text(item.contractNumber),
      productCode: productCode(item.productCode),
      waitingPeriodDays: int(item.waitingPeriodDays),
      waitingPeriodEndsAt: text(item.waitingPeriodEndsAt),
      members: int(item.members),
    })),
  };
}

/** Mensagem em português que a Edge Function devolve em `error.message`. */
export async function functionErrorMessage(error: unknown, fallback: string): Promise<string> {
  const context = (error as { context?: unknown } | null)?.context;
  if (context instanceof Response) {
    try {
      const body = (await context.clone().json()) as { error?: { message?: unknown } | string };
      const message = typeof body.error === "string" ? body.error : body.error?.message;
      if (typeof message === "string" && message.trim()) return message;
    } catch {
      // Resposta sem JSON: fica a mensagem padrão.
    }
  }
  return fallback;
}

async function invokePlanSale(body: Record<string, unknown>): Promise<Row> {
  const response = await supabase.functions.invoke(gestorFunction("plan-sale"), { body });
  const error: unknown = response.error;
  if (error) throw new Error(await functionErrorMessage(error, PLAN_SALE_GENERIC_ERROR));
  return asRow(asRow(response.data).result);
}

export interface PlanSaleQuoteInput {
  tenantSlug: string;
  offerCode: PlanOfferCode;
  householdId?: string;
  members?: PlanSaleMember[];
  beneficiaries?: PlanSaleDraftBeneficiary[];
  selectedComponentCodes?: string[];
}

export async function quotePlanSale(input: PlanSaleQuoteInput): Promise<PlanSaleQuote> {
  return parsePlanSaleQuote(await invokePlanSale({ action: "quote", ...input }));
}

export interface PlanSaleSellInput {
  tenantSlug: string;
  offerCode: PlanOfferCode;
  householdId: string;
  members: PlanSaleMember[];
  billingDay: number;
  sellerId?: string;
  selectedComponentCodes?: string[];
  idempotencyKey: string;
}

export async function sellPlan(input: PlanSaleSellInput): Promise<PlanSaleResult> {
  const result = await invokePlanSale({ action: "sell", ...input });
  return { quote: parsePlanSaleQuote(result), order: parsePlanSaleOrder(result.order) };
}

export function newPlanSaleKey(): string {
  return `venda-${crypto.randomUUID()}`;
}

export function offerCoverage(offer: PlanOfferCode): PlanSaleCoverage {
  return { funeral: offer !== "TELEMEDICINE_ONLY", telemedicine: offer !== "FUNERAL_ONLY" };
}

export interface DependentChoice {
  fullName: string;
  relationship: string;
  funeralCovered: boolean;
  telemedicineCovered: boolean;
}

/** Simulação sem dados pessoais: só papel e coberturas de cada vida. */
export function draftBeneficiaries(
  offer: PlanOfferCode,
  dependents: readonly DependentChoice[],
): PlanSaleDraftBeneficiary[] {
  const coverage = offerCoverage(offer);
  return [
    { role: "PRIMARY_HOLDER", ...coverage },
    ...dependents.map((dependent) => ({
      role: "DEPENDENT" as const,
      funeral: coverage.funeral && dependent.funeralCovered,
      telemedicine: coverage.telemedicine && dependent.telemedicineCovered,
    })),
  ];
}

export interface HouseholdPerson {
  personId: string;
  fullName: string;
  relationship: string;
  isPrimary: boolean;
}

function normalized(value: string): string {
  return value.trim().replace(/\s+/g, " ").toLocaleLowerCase("pt-BR");
}

/** Parentesco como o cadastro grava (vazio vira DEPENDENTE). */
function relationshipKey(value: string): string {
  return normalized(value || "DEPENDENTE") || "dependente";
}

/**
 * Liga as pessoas digitadas na tela às pessoas cadastradas na família
 * (titular pelo cadastro; dependentes por nome e parentesco).
 */
export function matchFamilyMembers(
  offer: PlanOfferCode,
  people: readonly HouseholdPerson[],
  dependents: readonly DependentChoice[],
): PlanSaleMember[] {
  const coverage = offerCoverage(offer);
  const holder = people.find((person) => person.isPrimary);
  if (!holder) throw new Error("Titular da família não encontrado no cadastro.");

  const keyOf = (name: string, relationship: string) =>
    `${normalized(name)}|${relationshipKey(relationship)}`;
  const choicesByKey = new Map<string, string>();
  for (const dependent of dependents) {
    const key = keyOf(dependent.fullName, dependent.relationship);
    const choice = `${dependent.funeralCovered}|${dependent.telemedicineCovered}`;
    const previous = choicesByKey.get(key);
    if (previous !== undefined && previous !== choice) {
      throw new Error(
        "Há pessoas com o mesmo nome e parentesco e coberturas diferentes. Diferencie os nomes.",
      );
    }
    choicesByKey.set(key, choice);
  }

  const used = new Set<string>([holder.personId]);
  const members: PlanSaleMember[] = [{ personId: holder.personId, ...coverage }];
  for (const dependent of dependents) {
    const key = keyOf(dependent.fullName, dependent.relationship);
    const person = people.find(
      (item) =>
        !item.isPrimary &&
        !used.has(item.personId) &&
        keyOf(item.fullName, item.relationship) === key,
    );
    if (!person) {
      throw new Error(
        `Dependente "${dependent.fullName.trim()}" não encontrado no cadastro da família.`,
      );
    }
    used.add(person.personId);
    members.push({
      personId: person.personId,
      funeral: coverage.funeral && dependent.funeralCovered,
      telemedicine: coverage.telemedicine && dependent.telemedicineCovered,
    });
  }
  return members;
}

export async function loadHouseholdPeople(householdId: string): Promise<HouseholdPerson[]> {
  const { data, error } = await supabase
    .from("household_members")
    .select("person_id, relationship, is_primary, left_at, people(full_name)")
    .eq("household_id", householdId);
  if (error) throw new Error("Não foi possível ler o cadastro da família.");
  return ((data ?? []) as Row[])
    .filter((row) => !row.left_at)
    .map((row) => ({
      personId: text(row.person_id),
      fullName: text(asRow(row.people).full_name),
      relationship: text(row.relationship),
      isPrimary: row.is_primary === true,
    }));
}

export interface ActiveSeller {
  id: string;
  name: string;
}

export async function loadActiveSellers(organizationId: string): Promise<ActiveSeller[]> {
  const { data, error } = await supabase
    .from("v_team_summary")
    .select("id, full_name, status")
    .eq("organization_id", organizationId)
    .eq("status", "ACTIVE")
    .order("full_name");
  if (error) throw new Error("Não foi possível carregar os vendedores.");
  return ((data ?? []) as Row[]).map((row) => ({ id: text(row.id), name: text(row.full_name) }));
}

/** Mensagens do cadastro de família (manual-customer) que podem ir para a tela. */
const familyMessagePrefixes = [
  "CPF",
  "Nome",
  "Vendedor",
  "Origem",
  "Contato",
  "Endereço",
  "Já existe",
  "Sem permissão",
];

export interface FamilyRegistrationInput {
  organizationId: string;
  sellerId: string;
  holder: { fullName: string; cpf: string; birthDate: string; phone: string; email: string };
  dependents: ReadonlyArray<Pick<DependentChoice, "fullName" | "relationship">>;
}

export async function registerFamilyForSale(input: FamilyRegistrationInput): Promise<string> {
  try {
    const created = await createManualCustomerFamily({
      organizationId: input.organizationId,
      sellerId: input.sellerId,
      customerOrigin: "NEW_ACQUISITION",
      titular: {
        fullName: input.holder.fullName.trim(),
        cpf: input.holder.cpf,
        ...(input.holder.birthDate ? { birthDate: input.holder.birthDate } : {}),
        contacts: [
          { kind: "WHATSAPP", value: input.holder.phone, isPrimary: true },
          { kind: "EMAIL", value: input.holder.email },
        ],
      },
      dependents: input.dependents.map((dependent) => ({
        fullName: dependent.fullName.trim(),
        relationship: dependent.relationship.trim(),
      })),
    });
    if (!created?.householdId) throw new Error("Cadastro da família sem retorno.");
    return created.householdId;
  } catch (error) {
    const message = await functionErrorMessage(error, "");
    const safe = familyMessagePrefixes.some((prefix) => message.startsWith(prefix));
    throw new Error(safe ? message : "Não foi possível cadastrar a família. Confira os dados.");
  }
}
