import { rawRpc } from "@/integrations/supabase/rpc";
import { num, numOrNull, rec, str } from "@/lib/eva/json-parse";
import { formatMoneyCents } from "@/lib/eva/v11/format";

// Funil por campanha, do gasto ao pago (flag eva.funil_campanha). Só leitura de
// eva_funil_campanha_report: contagens e valores agregados, nenhum dado pessoal. Todo número
// que o banco não conseguiu medir chega nulo e a tela mostra "sem medição", nunca zero.

export type FunilCampanhaRow = {
  id: string;
  name: string;
  spendCents: number | null;
  linkClicks: number | null;
  visits: number | null;
  whatsappClicks: number | null;
  leads: number;
  pixGenerated: number;
  paid: number;
  cacCents: number | null;
};

export type FunilCampanhaTotals = Omit<FunilCampanhaRow, "id" | "name">;

export type FunilCampanhaReport =
  | { enabled: false }
  | {
      enabled: true;
      period: { start: string; end: string };
      measured: { site: boolean; spend: boolean };
      rows: FunilCampanhaRow[];
      totals: FunilCampanhaTotals;
    };

function parseMetrics(raw: Record<string, unknown>): FunilCampanhaTotals {
  return {
    spendCents: numOrNull(raw.spend_cents),
    linkClicks: numOrNull(raw.link_clicks),
    visits: numOrNull(raw.visits),
    whatsappClicks: numOrNull(raw.whatsapp_clicks),
    leads: num(raw.leads),
    pixGenerated: num(raw.pix_generated),
    paid: num(raw.paid),
    cacCents: numOrNull(raw.cac_cents),
  };
}

export function parseFunilCampanhaReport(data: unknown): FunilCampanhaReport {
  const raw = rec(data);
  if (raw.enabled !== true) return { enabled: false };
  const period = rec(raw.period);
  const measured = rec(raw.measured);
  return {
    enabled: true,
    period: { start: str(period.start) ?? "", end: str(period.end) ?? "" },
    measured: { site: measured.site === true, spend: measured.spend === true },
    rows: (Array.isArray(raw.rows) ? raw.rows : []).map((item) => {
      const row = rec(item);
      return { id: str(row.id) ?? "", name: str(row.name) ?? "Campanha", ...parseMetrics(row) };
    }),
    totals: parseMetrics(rec(raw.totals)),
  };
}

export async function fetchFunilCampanhaReport(empresaId: string, start: string, end: string) {
  // rawRpc: o catálogo tipado vem dos tipos da produção, onde esta RPC ainda não existe.
  const { data, error } = await rawRpc("eva_funil_campanha_report", {
    p_empresa_id: empresaId,
    p_start: start,
    p_end: end,
  });
  if (error) {
    // Sem a migration (PGRST202) ou sem permissão (42501) o painel simplesmente não existe.
    const code = (error as { code?: unknown }).code;
    if (code === "PGRST202" || code === "42501") return { enabled: false } as FunilCampanhaReport;
    throw new Error("Não foi possível carregar o funil por campanha agora.");
  }
  return parseFunilCampanhaReport(data);
}

export const SEM_MEDICAO = "sem medição";

/** Contagem: nulo = "sem medição"; zero medido continua zero. */
export const funnelCount = (value: number | null) =>
  value === null ? SEM_MEDICAO : value.toLocaleString("pt-BR");

export const funnelMoney = (value: number | null) =>
  value === null ? SEM_MEDICAO : formatMoneyCents(value);
