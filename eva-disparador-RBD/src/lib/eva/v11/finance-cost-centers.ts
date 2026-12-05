// Centros de custo por negócio: só normaliza e formata o que o banco calcula
// (eva_finance_cost_center_config / eva_finance_cost_center_result). Rateio e margem ficam no SQL.

export const COST_ALLOCATION_TOTAL_BPS = 10000;

export type CostCenterOption = {
  id: string;
  code: string;
  name: string;
  active: boolean;
  productKeys: string[];
};

export type CostAllocationShare = { centerId: string; shareBps: number };

export type CostCenterSupplier = {
  key: string;
  label: string;
  shares: CostAllocationShare[];
  totalBps: number;
};

export type CostCenterConfigView = {
  enabled: boolean;
  centers: CostCenterOption[];
  suppliers: CostCenterSupplier[];
  products: Array<{ productKey: string; name: string }>;
};

export type CostCenterResultRow = {
  id: string;
  code: string;
  name: string;
  active: boolean;
  revenueCents: number;
  deductionsCents: number;
  costCents: number;
  marginCents: number;
  marginBps: number | null;
  payableCount: number;
};

export type CostCenterResultView = {
  enabled: boolean;
  month: string | null;
  centers: CostCenterResultRow[];
  unassigned: {
    revenueCents: number;
    deductionsCents: number;
    costCents: number;
    payableCount: number;
  };
  totals: { revenueCents: number; costCents: number; marginCents: number };
  dre: {
    grossRevenueCents: number;
    deductionsCents: number;
    directCostsCents: number;
    operatingExpensesCents: number;
  };
};

const SUPPLIER_LABELS: Record<string, string> = {
  lsx_invoice: "LSX (fatura da telemedicina)",
  infra_github: "GitHub",
  infra_supabase: "Supabase",
  infra_contabo: "Contabo (servidor)",
};

function asRecord(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function asArray(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function readString(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

function readInt(value: unknown): number {
  const parsed = typeof value === "string" ? Number(value) : value;
  return typeof parsed === "number" && Number.isFinite(parsed) ? Math.trunc(parsed) : 0;
}

export function supplierLabel(key: string): string {
  if (SUPPLIER_LABELS[key]) return SUPPLIER_LABELS[key];
  const words = key.replace(/^infra_/, "").replace(/_/g, " ");
  return `Fornecedor ${words}`;
}

export function normalizeCostCenterConfig(raw: unknown): CostCenterConfigView {
  const data = asRecord(raw);
  const seen = new Set<string>();
  const centers = asArray(data.centers).flatMap((item): CostCenterOption[] => {
    const row = asRecord(item);
    const id = readString(row.id);
    const code = readString(row.code);
    if (!id || !code || seen.has(id)) return [];
    seen.add(id);
    return [
      {
        id,
        code,
        name: readString(row.name) ?? code,
        active: row.active === true,
        productKeys: asArray(row.productKeys).flatMap((key) => {
          const value = readString(key);
          return value ? [value] : [];
        }),
      },
    ];
  });

  const sharesBySupplier = new Map<string, CostAllocationShare[]>();
  for (const item of asArray(data.allocations)) {
    const row = asRecord(item);
    const key = readString(row.supplierKey);
    const centerId = readString(row.centerId);
    const shareBps = readInt(row.shareBps);
    if (!key || !centerId || shareBps <= 0) continue;
    const list = sharesBySupplier.get(key) ?? [];
    list.push({ centerId, shareBps });
    sharesBySupplier.set(key, list);
  }

  const supplierKeys = new Set<string>();
  for (const key of asArray(data.supplierKeys)) {
    const value = readString(key);
    if (value) supplierKeys.add(value);
  }
  for (const key of sharesBySupplier.keys()) supplierKeys.add(key);

  const suppliers = [...supplierKeys].sort().map((key) => {
    const shares = sharesBySupplier.get(key) ?? [];
    return {
      key,
      label: supplierLabel(key),
      shares,
      totalBps: shares.reduce((sum, share) => sum + share.shareBps, 0),
    };
  });

  const products = asArray(data.products).flatMap((item) => {
    const row = asRecord(item);
    const productKey = readString(row.productKey);
    return productKey ? [{ productKey, name: readString(row.name) ?? productKey }] : [];
  });

  return { enabled: data.enabled === true, centers, suppliers, products };
}

export function normalizeCostCenterResult(raw: unknown): CostCenterResultView {
  const data = asRecord(raw);
  const centers = asArray(data.centers).flatMap((item): CostCenterResultRow[] => {
    const row = asRecord(item);
    const id = readString(row.id);
    if (!id) return [];
    const marginBps = row.marginBps;
    return [
      {
        id,
        code: readString(row.code) ?? "",
        name: readString(row.name) ?? "Centro sem nome",
        active: row.active === true,
        revenueCents: readInt(row.revenueCents),
        deductionsCents: readInt(row.deductionsCents),
        costCents: readInt(row.costCents),
        marginCents: readInt(row.marginCents),
        marginBps: marginBps === null || marginBps === undefined ? null : readInt(marginBps),
        payableCount: readInt(row.payableCount),
      },
    ];
  });
  const unassignedRaw = asRecord(data.unassigned);
  const unassigned = {
    revenueCents: readInt(unassignedRaw.revenueCents),
    deductionsCents: readInt(unassignedRaw.deductionsCents),
    costCents: readInt(unassignedRaw.costCents),
    payableCount: readInt(unassignedRaw.payableCount),
  };
  const dreRaw = asRecord(data.dre);
  const revenueCents = centers.reduce((sum, row) => sum + row.revenueCents, 0);
  const costCents = centers.reduce((sum, row) => sum + row.costCents, 0);
  const marginCents = centers.reduce((sum, row) => sum + row.marginCents, 0);
  return {
    enabled: data.enabled === true,
    month: readString(data.month),
    centers,
    unassigned,
    totals: { revenueCents, costCents, marginCents },
    dre: {
      grossRevenueCents: readInt(dreRaw.grossRevenueCents),
      deductionsCents: readInt(dreRaw.deductionsCents),
      directCostsCents: readInt(dreRaw.directCostsCents),
      operatingExpensesCents: readInt(dreRaw.operatingExpensesCents),
    },
  };
}

/** "33,33" ou "33.33" (por cento) -> 3333 bps. Valor inválido -> null. */
export function parsePercentToBps(input: string): number | null {
  const normalized = input.trim().replace("%", "").replace(",", ".");
  if (!/^\d{1,3}(\.\d{1,2})?$/.test(normalized)) return null;
  const bps = Math.round(Number(normalized) * 100);
  return bps >= 0 && bps <= COST_ALLOCATION_TOTAL_BPS ? bps : null;
}

export function formatBpsAsPercent(bps: number | null): string {
  if (bps === null) return "—";
  return `${(bps / 100).toLocaleString("pt-BR", { minimumFractionDigits: 0, maximumFractionDigits: 2 })}%`;
}

/** Valida o rateio digitado antes de mandar ao banco (o banco confere de novo). */
export function validateAllocationDraft(draft: Record<string, string>): {
  shares: CostAllocationShare[];
  totalBps: number;
  error: string | null;
} {
  const shares: CostAllocationShare[] = [];
  for (const [centerId, text] of Object.entries(draft)) {
    if (!text.trim()) continue;
    const bps = parsePercentToBps(text);
    if (bps === null) {
      return { shares: [], totalBps: 0, error: "Use porcentagens como 50 ou 33,33." };
    }
    if (bps > 0) shares.push({ centerId, shareBps: bps });
  }
  const totalBps = shares.reduce((sum, share) => sum + share.shareBps, 0);
  if (!shares.length) return { shares, totalBps, error: "Informe ao menos um centro." };
  if (totalBps !== COST_ALLOCATION_TOTAL_BPS) {
    return {
      shares,
      totalBps,
      error: `O rateio soma ${formatBpsAsPercent(totalBps)}; precisa somar 100%.`,
    };
  }
  return { shares, totalBps, error: null };
}

/** Mês corrente em São Paulo, no formato do input type="month" (aaaa-mm). */
export function currentMonthInSaoPaulo(now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
  }).formatToParts(now);
  const year = parts.find((part) => part.type === "year")?.value ?? "1970";
  const month = parts.find((part) => part.type === "month")?.value ?? "01";
  return `${year}-${month}`;
}

export function isOwnerRequiredError(error: unknown): boolean {
  return error instanceof Error && error.message.includes("revenda_owner_required");
}

const ERROR_MESSAGES: Record<string, string> = {
  cost_allocation_sum_invalid: "O rateio precisa somar 100%.",
  cost_allocation_center_invalid: "Escolha só centros ativos desta empresa.",
  cost_allocation_center_repeated: "Cada centro aparece uma vez no rateio.",
  cost_allocation_shares_invalid: "Confira as porcentagens do rateio.",
  cost_allocation_supplier_invalid: "Fornecedor inválido.",
  cost_center_in_use: "Este centro ainda recebe rateio ou produto; ajuste antes de desativar.",
  cost_center_product_taken: "Esse produto já leva receita para outro centro.",
  cost_center_product_unknown: "Produto não encontrado no catálogo.",
  cost_center_code_invalid: "Código do centro inválido.",
  cost_center_name_invalid: "O nome do centro precisa ter de 2 a 80 letras.",
  revenda_owner_required: "Só a Diretoria pode alterar centros e rateio.",
};

export function costCenterErrorMessage(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  const code = Object.keys(ERROR_MESSAGES).find((key) => message.includes(key));
  return code ? ERROR_MESSAGES[code] : "Não foi possível salvar. Tente novamente.";
}
