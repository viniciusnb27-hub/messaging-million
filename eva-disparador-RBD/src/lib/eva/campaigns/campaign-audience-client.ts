import { supabase } from "@/integrations/supabase/client";
import type { MeiAudienceResult } from "@/lib/eva/lead-vault/campaign-audience";

/**
 * Público de MEI da Base de Leads para a campanha (assistente "Nova campanha").
 * O navegador só pede; quem busca no Cofre e quem decide o que entra são o servidor e o banco.
 * A resposta traz contagens, nunca telefone.
 */
const PATH = "/api/lead-data/v1/campaign-audience";

export type MeiAudienceInput = {
  campaignId: string;
  runKey: string;
  quantity: number;
  filters: { uf: string; city: string; cnae: string; personType?: "mei" | "empresa" };
  product?: string;
  /** Segmento da campanha por cidade; o servidor deriva personType e iFood dele. */
  segmento?: "mei" | "b2b" | "restaurante";
  /** Fila piloto existente no Cofre; a composição permanece sob revisão no rascunho. */
  pilot?: string;
  /** 'on_send': importa também quem não foi checado; o chip confere o WhatsApp no envio. */
  whatsappCheck?: "on_send";
};
export type MeiAudienceSummary = Pick<
  MeiAudienceResult,
  "inserted" | "received" | "excluded" | "total" | "done" | "exhausted"
>;

export class MeiAudienceClientError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
  ) {
    super(code);
  }
}

async function post(body: Record<string, unknown>, fetchImpl: typeof fetch = fetch) {
  const { data } = await supabase.auth.getSession();
  const token = data.session?.access_token;
  if (!token) throw new MeiAudienceClientError(401, "unauthorized");
  const response = await fetchImpl(PATH, {
    method: "POST",
    credentials: "same-origin",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  const payload = (await response.json().catch(() => null)) as Record<string, unknown> | null;
  if (!response.ok)
    throw new MeiAudienceClientError(
      response.status,
      typeof payload?.error === "string" ? payload.error : "campaign_audience_failed",
    );
  return payload ?? {};
}

/** A Base de Leads está ligada neste ambiente? (falso = mostra o aviso, não esconde a opção) */
export async function fetchMeiAudienceEnabled(): Promise<boolean> {
  try {
    return (await post({ action: "status" })).enabled === true;
  } catch {
    return false;
  }
}

export async function importMeiAudience(input: MeiAudienceInput): Promise<MeiAudienceSummary> {
  const payload = await post(input);
  return payload as unknown as MeiAudienceSummary;
}

/**
 * Marca no Cofre quem já recebeu a abertura (ofertado, 90 dias) e confirma no banco.
 * Só age com a flag eva.campanhas_lotes_sequencia ligada e para o dono C-Level; devolve quantos marcou.
 */
export async function syncOfferedOnSend(campaignId: string): Promise<{ marked: number }> {
  const payload = await post({ action: "offered_sync", campaignId });
  return { marked: Number(payload.marked ?? 0) };
}

export const EXCLUSION_LABELS: Record<string, string> = {
  opt_out: "pediram para não receber",
  cliente: "já são clientes",
  cancelado: "são clientes cancelados",
  ja_recebeu_ou_em_outra_campanha: "já receberam ou estão em outra campanha",
  ja_na_campanha: "já estavam nesta campanha",
  repetido_no_lote: "repetidos",
  celular_invalido: "sem celular válido",
  sem_whatsapp_confirmado: "sem WhatsApp confirmado",
  cnpj_invalido: "com CNPJ inválido",
  limite_da_campanha: "acima do limite da campanha",
};

export function explainMeiAudienceError(error: unknown): string {
  const code = error instanceof MeiAudienceClientError ? error.code : "";
  if (code === "not_enabled") return "A Base de Leads ainda não está ligada neste ambiente.";
  if (code === "forbidden" || code === "unauthorized") return "Só a Diretoria usa a Base de Leads.";
  if (code === "lead_data_unavailable")
    return "A Base de Leads não respondeu agora. Tente de novo em instantes.";
  if (code === "campaign_not_draft") return "Esta campanha já não é um rascunho.";
  if (code === "whatsapp_check_pending")
    return "Nenhum contato com WhatsApp confirmado neste filtro. Se a checagem de WhatsApp da Base de Leads estiver desligada, peça para ligá-la; nenhum contato foi incluído.";
  return "Não foi possível buscar os contatos agora. Tente de novo.";
}

/** "pediram para não receber: 12 · repetidos: 3" para a revisão. */
export function describeExclusions(excluded: Record<string, number>): string[] {
  return Object.entries(excluded)
    .filter(([, count]) => count > 0)
    .map(([reason, count]) => `${count} ${EXCLUSION_LABELS[reason] ?? "ficaram de fora"}`);
}
