import { evaRpc } from "@/integrations/supabase/rpc";
import { fetchCrmRealStatuses, type CrmRealStatus } from "@/lib/eva/crm-status-real";

/**
 * Leads da franquia com as etapas novas do funil e o selo de status real (Trem 47 / F5a-2).
 * Contrato da F4 (frentes-28-10/f47-4-interface.md): `eva_funnel_lead_profiles` devolve a
 * chave da etapa e a fase de cada lead. Atrás da flag `eva.crm_funnel_phases`; sem ela (ou sem
 * a RPC publicada neste banco) a tela mostra só o selo de status, nunca os status antigos.
 */
export const FLAG_FUNIL_FASES = "eva.crm_funnel_phases";

/** Nomes das 13 etapas (chaves do contrato da F4). */
export const ETAPA_FUNIL_ROTULO: Record<string, string> = {
  NOVO_LEAD: "Novo lead",
  EM_CONTATO: "Em contato",
  QUALIFICADO: "Qualificado",
  DEGUSTACAO: "Degustação liberada",
  DEGUSTACAO_REALIZADA: "Degustação realizada",
  PROPOSTA: "Proposta enviada",
  AGUARDANDO_PAGAMENTO: "Aguardando pagamento inicial",
  CLIENTE_ATIVO: "Cliente ativo",
  CORTESIA: "Cortesia",
  EM_ATRASO: "Em atraso",
  SUSPENSO: "Suspenso",
  CANCELADO: "Cancelado",
  PERDIDO: "Perdido",
};

export const FASE_FUNIL_ROTULO: Record<string, string> = {
  ATRAIR: "Atrair",
  EXPERIMENTAR: "Experimentar",
  CONVERTER: "Converter",
  CLIENTE: "Cliente",
  RETER: "Reter",
  SAIDA: "Saída",
};

export type LeadFunil = {
  leadId: string;
  etapaKey: string | null;
  etapa: string | null;
  fase: string | null;
  comVendedor: boolean;
  proximaAcao: string | null;
};

const texto = (v: unknown) => (typeof v === "string" && v.trim() ? v.trim() : null);

export function parseLeadFunilProfiles(raw: unknown) {
  const map = new Map<string, LeadFunil>();
  if (!Array.isArray(raw)) return map;
  for (const row of raw as Array<Record<string, unknown>>) {
    const leadId = texto(row?.lead_id);
    if (!leadId) continue;
    const etapaKey = texto(row.funnel_key)?.toUpperCase() ?? null;
    const fase = texto(row.fase)?.toUpperCase() ?? null;
    map.set(leadId, {
      leadId,
      etapaKey,
      etapa: etapaKey ? (ETAPA_FUNIL_ROTULO[etapaKey] ?? null) : null,
      fase: fase ? (FASE_FUNIL_ROTULO[fase] ?? null) : null,
      comVendedor: row.com_vendedor === true,
      proximaAcao: texto(row.proxima_acao),
    });
  }
  return map;
}

const funcaoAusente = (e: { code?: string; message?: string }) =>
  e.code === "PGRST202" || /could not find the function/i.test(e.message ?? "");

/** Etapa e fase de cada lead. Sem a RPC neste banco, mapa vazio (a tela cai no selo de status). */
export async function fetchLeadFunilProfiles(empresaId: string, leadIds: string[]) {
  if (!leadIds.length) return new Map<string, LeadFunil>();
  const { data, error } = await evaRpc("eva_funnel_lead_profiles", {
    p_empresa_id: empresaId,
    p_lead_ids: leadIds.slice(0, 500),
  });
  if (error) {
    if (funcaoAusente(error)) return new Map<string, LeadFunil>();
    throw new Error("Não foi possível carregar as etapas dos leads.");
  }
  return parseLeadFunilProfiles(data);
}

export type LeadFunilLinha = {
  funil: LeadFunil | null;
  status: CrmRealStatus | null;
};

/** Etapas e selos juntos, uma consulta de cada; falha de um não derruba o outro. */
export async function fetchLeadsFunilLinhas(empresaId: string, leadIds: string[]) {
  const [perfis, status] = await Promise.allSettled([
    fetchLeadFunilProfiles(empresaId, leadIds),
    fetchCrmRealStatuses(leadIds),
  ]);
  const perfisMap = perfis.status === "fulfilled" ? perfis.value : new Map<string, LeadFunil>();
  const statusMap = status.status === "fulfilled" ? status.value : new Map<string, CrmRealStatus>();
  return {
    linhas: new Map<string, LeadFunilLinha>(
      leadIds.map((id) => [
        id,
        { funil: perfisMap.get(id) ?? null, status: statusMap.get(id) ?? null },
      ]),
    ),
    falhou: perfis.status === "rejected" && status.status === "rejected",
  };
}
