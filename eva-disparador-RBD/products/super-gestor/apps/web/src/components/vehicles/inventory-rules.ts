/**
 * Regras do estoque de veículos. Espelham as funções SQL da migration
 * 202610170012_vehicle_inventory.sql (status, transições, custo de preparação,
 * margem e dias em estoque) para a tela calcular igual ao banco.
 */

export const inventoryStatuses = [
  "DISPONIVEL",
  "RESERVADO",
  "VENDIDO",
  "ALUGADO",
  "MANUTENCAO",
  "INATIVO",
] as const;

export type InventoryStatus = (typeof inventoryStatuses)[number];

export type AssetStatus =
  "AVAILABLE" | "RESERVED" | "SOLD" | "RENTED" | "LEASED" | "MAINTENANCE" | "INACTIVE";

const assetToInventory: Record<AssetStatus, InventoryStatus> = {
  AVAILABLE: "DISPONIVEL",
  RESERVED: "RESERVADO",
  SOLD: "VENDIDO",
  RENTED: "ALUGADO",
  LEASED: "ALUGADO",
  MAINTENANCE: "MANUTENCAO",
  INACTIVE: "INATIVO",
};

const inventoryToAsset: Record<InventoryStatus, AssetStatus> = {
  DISPONIVEL: "AVAILABLE",
  RESERVADO: "RESERVED",
  VENDIDO: "SOLD",
  ALUGADO: "RENTED",
  MANUTENCAO: "MAINTENANCE",
  INATIVO: "INACTIVE",
};

export function isInventoryStatus(value: unknown): value is InventoryStatus {
  return typeof value === "string" && (inventoryStatuses as readonly string[]).includes(value);
}

/** Mesmo mapa de `app.vehicle_inventory_status`. Código desconhecido devolve null. */
export function inventoryStatusFromAsset(
  status: string | null | undefined,
): InventoryStatus | null {
  const key = String(status ?? "").toUpperCase() as AssetStatus;
  return assetToInventory[key] ?? null;
}

/** Mesmo mapa de `app.vehicle_asset_status`. */
export function assetStatusFromInventory(status: InventoryStatus): AssetStatus {
  return inventoryToAsset[status];
}

const transitions: Record<InventoryStatus, readonly InventoryStatus[]> = {
  DISPONIVEL: ["RESERVADO", "VENDIDO", "ALUGADO", "MANUTENCAO", "INATIVO"],
  RESERVADO: ["DISPONIVEL", "VENDIDO"],
  VENDIDO: [],
  ALUGADO: ["DISPONIVEL", "MANUTENCAO"],
  MANUTENCAO: ["DISPONIVEL", "INATIVO"],
  INATIVO: ["DISPONIVEL"],
};

/** Mesmo resultado de `app.vehicle_inventory_transition_allowed`. */
export function canTransition(from: InventoryStatus, to: InventoryStatus): boolean {
  return transitions[from].includes(to);
}

export function nextStatuses(from: InventoryStatus): readonly InventoryStatus[] {
  return transitions[from];
}

export const inventoryStatusLabels: Record<
  InventoryStatus,
  { label: string; tone: "neutral" | "success" | "warning" | "danger" | "info" }
> = {
  DISPONIVEL: { label: "Disponível", tone: "success" },
  RESERVADO: { label: "Reservado", tone: "warning" },
  VENDIDO: { label: "Vendido", tone: "info" },
  ALUGADO: { label: "Alugado", tone: "info" },
  MANUTENCAO: { label: "Manutenção", tone: "danger" },
  INATIVO: { label: "Inativo", tone: "neutral" },
};

// ---------------------------------------------------------------------------
// Datas (yyyy-mm-dd, sem fuso: o banco usa a data de America/Sao_Paulo)
// ---------------------------------------------------------------------------

const isoDatePattern = /^(\d{4})-(\d{2})-(\d{2})$/;

export function parseIsoDate(value: string): number {
  const match = isoDatePattern.exec(value);
  if (!match) throw new Error(`Data inválida: ${value}`);
  const [, year, month, day] = match;
  const time = Date.UTC(Number(year), Number(month) - 1, Number(day));
  const check = new Date(time).toISOString().slice(0, 10);
  if (check !== value) throw new Error(`Data inválida: ${value}`);
  return time;
}

export function addDays(isoDate: string, days: number): string {
  return new Date(parseIsoDate(isoDate) + days * 86_400_000).toISOString().slice(0, 10);
}

/** Hoje em America/Sao_Paulo, no formato yyyy-mm-dd. */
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

/**
 * Dias em estoque: da entrada até a saída (venda) ou até hoje. Nunca negativo.
 * Mesmo cálculo da coluna `days_in_stock` da view `app_vehicle_inventory`.
 */
export function daysInStock(entryDate: string, exitDate: string | null, today: string): number {
  const end = parseIsoDate(exitDate ?? today);
  const start = parseIsoDate(entryDate);
  return Math.max(Math.round((end - start) / 86_400_000), 0);
}

export const stockAgeBands = [
  { id: "ALL", label: "Qualquer tempo", min: 0, max: Number.POSITIVE_INFINITY },
  { id: "UP_TO_30", label: "Até 30 dias", min: 0, max: 30 },
  { id: "31_TO_60", label: "31 a 60 dias", min: 31, max: 60 },
  { id: "61_TO_90", label: "61 a 90 dias", min: 61, max: 90 },
  { id: "OVER_90", label: "Mais de 90 dias", min: 91, max: Number.POSITIVE_INFINITY },
] as const;

export type StockAgeBand = (typeof stockAgeBands)[number]["id"];

export function inStockAgeBand(days: number, band: StockAgeBand): boolean {
  const config = stockAgeBands.find((item) => item.id === band) ?? stockAgeBands[0];
  return days >= config.min && days <= config.max;
}

// ---------------------------------------------------------------------------
// Custos e margem (centavos em bigint)
// ---------------------------------------------------------------------------

export type ExpenseCategory =
  | "MAINTENANCE"
  | "INSURANCE"
  | "TAX"
  | "LICENSING"
  | "CONDOMINIUM"
  | "PROPERTY_TAX"
  | "UTILITY"
  | "REPAIR"
  | "FINE"
  | "OTHER";

export interface ExpenseForCost {
  /** ExpenseCategory; código desconhecido nunca conta como preparação. */
  category: string;
  /** OPEN, PAID ou CANCELLED. */
  status: string;
  amountCents: bigint;
  /** Vencimento, pagamento ou lançamento, nesta ordem (yyyy-mm-dd). */
  date: string | null;
}

const preparationCategories = new Set<string>([
  "MAINTENANCE",
  "REPAIR",
  "LICENSING",
  "TAX",
  "INSURANCE",
  "OTHER",
]);

/** Mesmo critério de `app.vehicle_expense_is_preparation`. */
export function isPreparationExpense(
  expense: ExpenseForCost,
  stockEntryDate: string | null,
): boolean {
  if (expense.status === "CANCELLED") return false;
  if (!preparationCategories.has(expense.category)) return false;
  if (!stockEntryDate || !expense.date) return true;
  return parseIsoDate(expense.date) >= parseIsoDate(stockEntryDate);
}

export function sumPreparationCosts(
  expenses: readonly ExpenseForCost[],
  stockEntryDate: string | null,
): bigint {
  return expenses
    .filter((expense) => isPreparationExpense(expense, stockEntryDate))
    .reduce((total, expense) => total + expense.amountCents, 0n);
}

/** Divisão com arredondamento metade para longe do zero (igual a round() do Postgres). */
export function roundDivide(numerator: bigint, denominator: bigint): bigint {
  if (denominator === 0n) throw new Error("Divisão por zero.");
  const negative = numerator < 0n !== denominator < 0n;
  const n = numerator < 0n ? -numerator : numerator;
  const d = denominator < 0n ? -denominator : denominator;
  const quotient = n / d;
  const rounded = (n % d) * 2n >= d ? quotient + 1n : quotient;
  return negative ? -rounded : rounded;
}

export interface MarginInput {
  purchasePriceCents: bigint | null;
  listedPriceCents: bigint | null;
  minimumPriceCents?: bigint | null;
  preparationCostCents: bigint;
}

export interface MarginEstimate {
  totalCostCents: bigint;
  estimatedMarginCents: bigint | null;
  estimatedMarginBasisPoints: number | null;
  minimumMarginCents: bigint | null;
}

/**
 * Margem estimada = preço anunciado − (compra + preparação). Em pontos-base
 * sobre o preço anunciado. Sem preço anunciado, não há margem.
 */
export function estimateMargin(input: MarginInput): MarginEstimate {
  const totalCostCents = (input.purchasePriceCents ?? 0n) + input.preparationCostCents;
  const listed = input.listedPriceCents;
  const estimatedMarginCents = listed === null ? null : listed - totalCostCents;
  const estimatedMarginBasisPoints =
    listed === null || listed <= 0n || estimatedMarginCents === null
      ? null
      : Number(roundDivide(estimatedMarginCents * 10_000n, listed));
  const minimum = input.minimumPriceCents ?? null;
  return {
    totalCostCents,
    estimatedMarginCents,
    estimatedMarginBasisPoints,
    minimumMarginCents: minimum === null ? null : minimum - totalCostCents,
  };
}

// ---------------------------------------------------------------------------
// Validação dos formulários (mesmas regras dos comandos SQL)
// ---------------------------------------------------------------------------

export interface PriceDraft {
  listedPriceCents: bigint | null;
  minimumPriceCents: bigint | null;
  purchasePriceCents: bigint | null;
  stockEntryDate: string;
}

export function validatePriceDraft(draft: PriceDraft, today: string): Record<string, string> {
  const errors: Record<string, string> = {};
  if (draft.listedPriceCents === null || draft.listedPriceCents <= 0n) {
    errors.listedPrice = "Informe o preço anunciado.";
  }
  if (draft.minimumPriceCents !== null) {
    if (draft.minimumPriceCents <= 0n) {
      errors.minimumPrice = "O preço mínimo deve ser maior que zero.";
    } else if (
      draft.listedPriceCents !== null &&
      draft.minimumPriceCents > draft.listedPriceCents
    ) {
      errors.minimumPrice = "O preço mínimo não pode passar do anunciado.";
    }
  }
  if (draft.purchasePriceCents !== null && draft.purchasePriceCents < 0n) {
    errors.purchasePrice = "Preço de compra inválido.";
  }
  if (!isoDatePattern.test(draft.stockEntryDate)) {
    errors.stockEntryDate = "Informe a data de entrada.";
  } else {
    try {
      if (parseIsoDate(draft.stockEntryDate) > parseIsoDate(today)) {
        errors.stockEntryDate = "A entrada não pode ser no futuro.";
      }
    } catch {
      errors.stockEntryDate = "Data de entrada inválida.";
    }
  }
  return errors;
}

export const MAX_RESERVATION_DAYS = 30;

export interface ReservationDraft {
  counterpartyId: string;
  reservedUntil: string;
}

export function validateReservationDraft(
  draft: ReservationDraft,
  status: InventoryStatus,
  today: string,
): Record<string, string> {
  const errors: Record<string, string> = {};
  if (!canTransition(status, "RESERVADO")) {
    errors.status = "Só veículo disponível pode ser reservado.";
  }
  if (!draft.counterpartyId) errors.counterpartyId = "Selecione o cliente.";
  if (!isoDatePattern.test(draft.reservedUntil)) {
    errors.reservedUntil = "Informe a validade da reserva.";
  } else {
    try {
      const until = parseIsoDate(draft.reservedUntil);
      if (
        until < parseIsoDate(today) ||
        until > parseIsoDate(addDays(today, MAX_RESERVATION_DAYS))
      ) {
        errors.reservedUntil = `A validade vai de hoje até ${MAX_RESERVATION_DAYS} dias.`;
      }
    } catch {
      errors.reservedUntil = "Validade inválida.";
    }
  }
  return errors;
}

// ---------------------------------------------------------------------------
// Filtros da grade
// ---------------------------------------------------------------------------

export interface InventoryFilterable {
  inventoryStatus: InventoryStatus;
  make: string;
  model: string;
  name: string;
  code: string;
  plateMasked: string | null;
  listedPriceCents: bigint | null;
  daysInStock: number;
}

export interface InventoryFilters {
  status: InventoryStatus | "ALL";
  make: string;
  minPriceCents: bigint | null;
  maxPriceCents: bigint | null;
  stockAge: StockAgeBand;
  search: string;
}

export const emptyInventoryFilters: InventoryFilters = {
  status: "ALL",
  make: "",
  minPriceCents: null,
  maxPriceCents: null,
  stockAge: "ALL",
  search: "",
};

function folded(value: string): string {
  return value.normalize("NFD").replace(/[̀-ͯ]/g, "").toLocaleLowerCase("pt-BR");
}

function alphanumeric(value: string): string {
  return value.toUpperCase().replace(/[^A-Z0-9]/g, "");
}

/**
 * A placa vem mascarada do banco ("***1D23"). A busca acha o veículo quando a
 * parte visível aparece no texto digitado (placa inteira) ou vice-versa.
 */
export function matchesPlate(plateMasked: string | null, query: string): boolean {
  if (!plateMasked) return false;
  const visible = alphanumeric(plateMasked);
  const typed = alphanumeric(query);
  if (!visible || typed.length < 3) return false;
  return visible.includes(typed) || typed.endsWith(visible);
}

export function matchesSearch(item: InventoryFilterable, query: string): boolean {
  const trimmed = query.trim();
  if (!trimmed) return true;
  if (matchesPlate(item.plateMasked, trimmed)) return true;
  const haystack = folded(`${item.make} ${item.model} ${item.name} ${item.code}`);
  return folded(trimmed)
    .split(/\s+/)
    .every((word) => haystack.includes(word));
}

export function filterInventory<T extends InventoryFilterable>(
  items: readonly T[],
  filters: InventoryFilters,
): T[] {
  return items.filter((item) => {
    if (filters.status !== "ALL" && item.inventoryStatus !== filters.status) return false;
    if (filters.make && folded(item.make) !== folded(filters.make)) return false;
    if (filters.minPriceCents !== null || filters.maxPriceCents !== null) {
      if (item.listedPriceCents === null) return false;
      if (filters.minPriceCents !== null && item.listedPriceCents < filters.minPriceCents) {
        return false;
      }
      if (filters.maxPriceCents !== null && item.listedPriceCents > filters.maxPriceCents) {
        return false;
      }
    }
    if (!inStockAgeBand(item.daysInStock, filters.stockAge)) return false;
    return matchesSearch(item, filters.search);
  });
}

export function distinctMakes(items: readonly { make: string }[]): string[] {
  return [...new Set(items.map((item) => item.make.trim()).filter(Boolean))].sort((a, b) =>
    a.localeCompare(b, "pt-BR"),
  );
}

/** "R$ 45.900,00" ou "45900" -> 4590000n. Vazio -> null. Valor inválido lança erro. */
export function parseMoneyInput(value: string): bigint | null {
  const normalized = value
    .trim()
    .replace(/\s/g, "")
    .replace(/^R\$/i, "")
    .replace(/\./g, "")
    .replace(",", ".");
  if (!normalized) return null;
  if (!/^\d+(?:\.\d{1,2})?$/.test(normalized)) throw new Error("Valor monetário inválido.");
  const [integer = "0", decimals = ""] = normalized.split(".");
  return BigInt(integer) * 100n + BigInt(decimals.padEnd(2, "0"));
}

/** 4590000n -> "45.900,00" (para preencher campo de formulário). */
export function centsToInput(value: bigint | null): string {
  if (value === null) return "";
  const negative = value < 0n;
  const absolute = negative ? -value : value;
  const integer = (absolute / 100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${negative ? "-" : ""}${integer},${(absolute % 100n).toString().padStart(2, "0")}`;
}

/** 1234 -> "12,3%". */
export function formatBasisPoints(value: number | null): string {
  if (value === null) return "—";
  return `${(value / 100).toLocaleString("pt-BR", {
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  })}%`;
}

/** Link do botão "Vender": abre a nova venda com o veículo pré-selecionado. */
export function saleOperationPath(assetId: string): string {
  const params = new URLSearchParams({ tipo: "vehicle-sale", assetId });
  return `/operacoes/nova?${params.toString()}`;
}

/** Quem pode receber o botão "Vender" agora. */
export function canStartSale(status: InventoryStatus): boolean {
  // O comando de venda exige o ativo AVAILABLE; reserva manual precisa ser
  // liberada antes; reserva de contrato sai pelo encerramento do contrato.
  return status === "DISPONIVEL";
}
