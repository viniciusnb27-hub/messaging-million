/**
 * Funil por papel (Trem 50 / F50-J). Só VISÃO: os dados e as etapas do funil são os mesmos; muda
 * como o quadro agrupa as colunas para cada papel. Atrás da flag `eva.crm_funil_por_papel`
 * (desligada). As etapas são casadas pela chave (`funnel_key`), nunca pelo nome exibido.
 */
import type { Lead, Stage } from "@/components/crm/types";
import { isOverdue, type LeadProfile } from "@/lib/eva/funnel-phases";

export const FLAG_FUNIL_POR_PAPEL = "eva.crm_funil_por_papel";

export type FunilPapel = "supervisor" | "vendedor";

/** Prefixo do id das colunas agrupadas do vendedor (não são etapas de verdade). */
export const COLUNA_VENDEDOR_PREFIXO = "col:";

export const DIAS_FECHADO = 30;

const normalizar = (valor: string | null | undefined) =>
  (valor ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toUpperCase()
    .replace(/[^A-Z0-9]+/g, "_")
    .replace(/^_|_$/g, "");

/** Chave canônica da etapa (aceita as variações de slug que o banco já usou). */
const ALIAS: Readonly<Record<string, string>> = {
  DEGUSTACAO_LIBERADA: "DEGUSTACAO",
  PROPOSTA_ENVIADA: "PROPOSTA",
  AGUARDANDO_PAGAMENTO_INICIAL: "AGUARDANDO_PAGAMENTO",
};

export function chaveDaEtapa(stage: Pick<Stage, "funnel_key">): string | null {
  const chave = normalizar(stage.funnel_key);
  if (!chave) return null;
  return ALIAS[chave] ?? chave;
}

export type ColunaVendedorId = "novos" | "atendimento" | "proposta" | "pagamento" | "fechado";

export type ColunaVendedor = {
  id: ColunaVendedorId;
  label: string;
  /** Chaves das etapas que entram na coluna; a primeira é para onde o arraste leva o lead. */
  chaves: readonly string[];
};

export const COLUNAS_VENDEDOR: readonly ColunaVendedor[] = [
  {
    id: "novos",
    label: "Novos para mim",
    chaves: ["NOVO_LEAD", "EM_CONTATO", "QUALIFICADO"],
  },
  {
    id: "atendimento",
    label: "Em atendimento",
    chaves: ["DEGUSTACAO", "DEGUSTACAO_REALIZADA"],
  },
  { id: "proposta", label: "Proposta", chaves: ["PROPOSTA"] },
  { id: "pagamento", label: "Aguardando pagamento", chaves: ["AGUARDANDO_PAGAMENTO"] },
  { id: "fechado", label: "Fechado (30 dias)", chaves: ["CLIENTE_ATIVO", "PERDIDO"] },
];

/** Etapas que o vendedor não vê no quadro dele. */
export const CHAVES_ESCONDIDAS_DO_VENDEDOR: readonly string[] = [
  "CORTESIA",
  "EM_ATRASO",
  "SUSPENSO",
  "CANCELADO",
  "COM_VENDEDOR",
];

export function colunaDaChave(chave: string | null): ColunaVendedor | null {
  if (!chave) return null;
  return COLUNAS_VENDEDOR.find((coluna) => coluna.chaves.includes(chave)) ?? null;
}

export type ColunaVendedorMontada = {
  coluna: ColunaVendedor;
  /** Id usado pelo quadro (`col:<id>`). */
  boardId: string;
  stageIds: string[];
  /** Etapa de destino quando o lead é solto na coluna: a 1ª etapa da coluna. */
  dropStageId: string | null;
};

/** Monta as 5 colunas do vendedor a partir das etapas reais do funil (por chave). */
export function montarColunasVendedor(
  stages: ReadonlyArray<Pick<Stage, "id" | "funnel_key" | "archived_at">>,
): ColunaVendedorMontada[] {
  const ativas = stages.filter((stage) => !stage.archived_at);
  return COLUNAS_VENDEDOR.map((coluna) => {
    const stageIds: string[] = [];
    for (const chave of coluna.chaves) {
      const stage = ativas.find((item) => chaveDaEtapa(item) === chave);
      if (stage) stageIds.push(stage.id);
    }
    return {
      coluna,
      boardId: `${COLUNA_VENDEDOR_PREFIXO}${coluna.id}`,
      stageIds,
      dropStageId: stageIds[0] ?? null,
    };
  }).filter((montada) => montada.stageIds.length > 0);
}

/** Id de coluna agrupada -> etapa real de destino (ou o próprio id, se já for uma etapa). */
export function etapaDeDestinoDoArraste(
  alvoId: string,
  colunas: ReadonlyArray<ColunaVendedorMontada>,
): string | null {
  if (!alvoId.startsWith(COLUNA_VENDEDOR_PREFIXO)) return alvoId;
  return colunas.find((coluna) => coluna.boardId === alvoId)?.dropStageId ?? null;
}

const DIA_MS = 86_400_000;

/** Fechado só mostra o que mudou nos últimos 30 dias (data da etapa, senão a última atualização). */
export function fechadoRecente(
  lead: Pick<Lead, "updated_at">,
  profile: Pick<LeadProfile, "stageSince"> | undefined,
  agora = Date.now(),
): boolean {
  const data = Date.parse(profile?.stageSince ?? lead.updated_at);
  if (!Number.isFinite(data)) return true;
  return agora - data <= DIAS_FECHADO * DIA_MS;
}

export type LeadParaFunil = { lead: Lead; profile?: LeadProfile };

/**
 * Leads de cada coluna do vendedor. Só os leads dele; etapas escondidas e etapas fora das colunas
 * ficam de fora; "Fechado" respeita os 30 dias.
 */
export function leadsPorColunaVendedor(
  leads: ReadonlyArray<LeadParaFunil>,
  stageById: ReadonlyMap<string, Pick<Stage, "funnel_key">>,
  sellerUserId: string | null | undefined,
  agora = Date.now(),
): Map<ColunaVendedorId, LeadParaFunil[]> {
  const out = new Map<ColunaVendedorId, LeadParaFunil[]>();
  for (const item of leads) {
    if (!sellerUserId || item.lead.assigned_seller_id !== sellerUserId) continue;
    const stage = stageById.get(item.lead.stage_id);
    const chave = stage ? chaveDaEtapa(stage) : null;
    if (!chave || CHAVES_ESCONDIDAS_DO_VENDEDOR.includes(chave)) continue;
    const coluna = colunaDaChave(chave);
    if (!coluna) continue;
    if (coluna.id === "fechado" && !fechadoRecente(item.lead, item.profile, agora)) continue;
    const lista = out.get(coluna.id);
    if (lista) lista.push(item);
    else out.set(coluna.id, [item]);
  }
  return out;
}

// ── Supervisor ───────────────────────────────────────────────────────────────────────────────

const CHAVES_ENCERRADAS = ["PERDIDO", "CANCELADO", "CLIENTE_ATIVO", "CORTESIA"];

/**
 * "Sem resposta do vendedor": o lead está com um vendedor e o prazo da etapa já venceu. A
 * supervisora usa isto para redistribuir. Lead sem dono (com a Eva) e etapa encerrada ficam fora.
 */
export function semRespostaDoVendedor(
  lead: Pick<Lead, "assigned_seller_id" | "stage_id">,
  profile: LeadProfile | undefined,
  stageById: ReadonlyMap<string, Pick<Stage, "funnel_key">>,
  agora = Date.now(),
): boolean {
  if (!lead.assigned_seller_id) return false;
  const stage = stageById.get(lead.stage_id);
  const chave = stage ? chaveDaEtapa(stage) : null;
  if (chave && CHAVES_ENCERRADAS.includes(chave)) return false;
  return isOverdue(profile, agora);
}

export function contarSemResposta(
  leads: ReadonlyArray<LeadParaFunil>,
  stageById: ReadonlyMap<string, Pick<Stage, "funnel_key">>,
  agora = Date.now(),
): number {
  return leads.filter((item) => semRespostaDoVendedor(item.lead, item.profile, stageById, agora))
    .length;
}
