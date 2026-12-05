// Contas de infraestrutura (GitHub, Supabase, Contabo) lidas todo dia e lançadas em contas a
// pagar. A tela só lê o JSON da RPC eva_infra_billing_status (valores, datas e códigos fixos,
// nunca token nem resposta do fornecedor).
import { evaRpc } from "@/integrations/supabase/rpc";

export type InfraSupplierKey = "infra_contabo" | "infra_github" | "infra_supabase";

export const INFRA_SUPPLIER_NAME: Record<InfraSupplierKey, string> = {
  infra_contabo: "Contabo",
  infra_github: "GitHub",
  infra_supabase: "Supabase",
};

export type InfraLatest = {
  competenceMonth: string;
  currency: "BRL" | "USD" | "EUR";
  originalCents: number;
  fxRate: number | null;
  amountCents: number;
  readAt: string;
  dueDate: string;
  payableStatus: string | null;
};

export type InfraSupplier = {
  supplierKey: InfraSupplierKey;
  dueDay: number;
  lastAttemptAt: string | null;
  lastSuccessAt: string | null;
  lastError: string | null;
  latest: InfraLatest | null;
};

export type InfraBillingStatus = { enabled: boolean; suppliers: InfraSupplier[] };

const isRecord = (v: unknown): v is Record<string, unknown> =>
  typeof v === "object" && v !== null && !Array.isArray(v);
const str = (v: unknown) => (typeof v === "string" ? v : null);
const int = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : 0);

function parseLatest(raw: unknown): InfraLatest | null {
  if (!isRecord(raw)) return null;
  const currency = raw.currency === "USD" || raw.currency === "EUR" ? raw.currency : "BRL";
  return {
    competenceMonth: str(raw.competenceMonth) ?? "",
    currency,
    originalCents: int(raw.originalCents),
    fxRate: typeof raw.fxRate === "number" ? raw.fxRate : null,
    amountCents: int(raw.amountCents),
    readAt: str(raw.readAt) ?? "",
    dueDate: str(raw.dueDate) ?? "",
    payableStatus: str(raw.payableStatus),
  };
}

export function parseInfraBillingStatus(raw: unknown): InfraBillingStatus {
  const root = isRecord(raw) ? raw : {};
  const list = Array.isArray(root.suppliers) ? root.suppliers : [];
  const suppliers: InfraSupplier[] = [];
  for (const item of list) {
    if (!isRecord(item)) continue;
    const key = item.supplierKey;
    if (key !== "infra_contabo" && key !== "infra_github" && key !== "infra_supabase") continue;
    suppliers.push({
      supplierKey: key,
      dueDay: int(item.dueDay) || 1,
      lastAttemptAt: str(item.lastAttemptAt),
      lastSuccessAt: str(item.lastSuccessAt),
      lastError: str(item.lastError),
      latest: parseLatest(item.latest),
    });
  }
  return { enabled: root.enabled === true, suppliers };
}

const ERROR_TEXT: Record<string, string> = {
  secret_missing: "Falta cadastrar a credencial deste fornecedor",
  ptax_unavailable: "Câmbio do dia indisponível",
};

/** Código fixo → frase em português. */
export function infraErrorText(code: string | null): string {
  if (!code) return "";
  if (ERROR_TEXT[code]) return ERROR_TEXT[code];
  if (/_(401|403)$|auth/.test(code)) return "O fornecedor recusou a credencial";
  if (/_404$/.test(code)) return "Organização não encontrada ou sem permissão";
  if (/unexpected_response/.test(code)) return "Resposta inesperada do fornecedor";
  return "Falha na leitura";
}

/** "2026-10-01" → "10/2026". */
export function infraMonthLabel(month: string): string {
  const match = /^(\d{4})-(\d{2})/.exec(month);
  return match ? `${match[2]}/${match[1]}` : "—";
}

export async function fetchInfraBillingStatus(empresaId: string): Promise<InfraBillingStatus> {
  const { data, error } = await evaRpc("eva_infra_billing_status", { p_empresa_id: empresaId });
  if (error) throw new Error("Não foi possível ler as contas de infraestrutura agora.");
  return parseInfraBillingStatus(data);
}

export async function setInfraDueDay(input: {
  empresaId: string;
  supplierKey: InfraSupplierKey;
  dueDay: number;
}) {
  const { error } = await evaRpc("eva_infra_billing_config_set", {
    p_empresa_id: input.empresaId,
    p_supplier_key: input.supplierKey,
    p_due_day: input.dueDay,
  });
  if (error) throw new Error("Não foi possível salvar o dia do vencimento.");
}
