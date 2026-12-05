/**
 * Painel "dinheiro por CNPJ" (eva_finance_cnpj_money_summary, 20261031236300). Os números
 * vêm prontos do banco; aqui só a leitura defensiva e o rótulo de cada conta.
 */
export type CnpjMoneyTotals = {
  revenueCents: number;
  receivedCents: number;
  openCents: number;
  overdueCents: number;
};

export type CnpjMoneyRow = CnpjMoneyTotals & {
  key: string;
  empresaName: string;
  ownerKind: "platform" | "customer";
  legacyAccount: boolean;
  legalDocument: string | null;
  legalName: string;
};

export type CnpjMoneySummary = {
  enabled: boolean;
  periodMonth: string;
  rows: CnpjMoneyRow[];
  own: CnpjMoneyTotals;
  customer: CnpjMoneyTotals;
};

const ZERO: CnpjMoneyTotals = { revenueCents: 0, receivedCents: 0, openCents: 0, overdueCents: 0 };

function record(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function cents(value: unknown): number {
  return typeof value === "number" && Number.isSafeInteger(value) ? value : 0;
}

function totals(value: unknown): CnpjMoneyTotals {
  const item = record(value);
  if (!item) return ZERO;
  return {
    revenueCents: cents(item.revenueCents),
    receivedCents: cents(item.receivedCents),
    openCents: cents(item.openCents),
    overdueCents: cents(item.overdueCents),
  };
}

export function readCnpjMoneySummary(value: unknown): CnpjMoneySummary {
  const summary = record(value);
  const rows = Array.isArray(summary?.rows) ? summary.rows : [];
  const all = record(summary?.totals);
  return {
    enabled: summary?.enabled === true,
    periodMonth: typeof summary?.periodMonth === "string" ? summary.periodMonth : "",
    own: totals(all?.own),
    customer: totals(all?.customer),
    rows: rows.flatMap((raw, index) => {
      const row = record(raw);
      if (!row || typeof row.empresaId !== "string") return [];
      return [
        {
          ...totals(row),
          key: `${row.empresaId}:${typeof row.billingAccountId === "string" ? row.billingAccountId : "legado"}:${index}`,
          empresaName: typeof row.empresaName === "string" ? row.empresaName : "Empresa",
          ownerKind: row.ownerKind === "customer" ? "customer" : "platform",
          legacyAccount: row.legacyAccount === true,
          legalDocument:
            typeof row.legalDocument === "string" && /^\d{14}$/.test(row.legalDocument)
              ? row.legalDocument
              : null,
          legalName:
            typeof row.legalName === "string"
              ? row.legalName
              : typeof row.empresaName === "string"
                ? row.empresaName
                : "Empresa",
        },
      ];
    }),
  };
}

/** 67043320000108 → 67.043.320/0001-08 */
export function formatCnpj(value: string | null): string {
  if (!value || !/^\d{14}$/.test(value)) return "CNPJ não cadastrado";
  return value.replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, "$1.$2.$3/$4-$5");
}

export function ownerKindLabel(row: Pick<CnpjMoneyRow, "ownerKind" | "legacyAccount">): string {
  if (row.ownerKind === "customer") return "Dinheiro de cliente";
  return row.legacyAccount ? "Dinheiro próprio (conta padrão da MobiMedical)" : "Dinheiro próprio";
}
