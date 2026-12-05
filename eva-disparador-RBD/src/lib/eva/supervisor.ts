import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Supervisor do Flow (W7): o vigia que confere o Flow de hora em hora. Este módulo só LÊ e dispara a
 * correção de 1 clique pelas RPCs eva_supervisor_*; as regras moram no banco. A tela do Flow (W2) usa
 * `porLead` para destacar o lead no fluxograma e a aba Agentes (W3) usa o resumo do card "Supervisor".
 * Sem dado pessoal: só ids, códigos e textos fixos em português.
 */
export type SupervisorSeveridade = "INFO" | "WARNING" | "ERROR" | "BLOCKING";

export type SupervisorProblema = {
  id: string;
  checagem: string;
  titulo: string;
  leadId: string | null;
  refId: string | null;
  severidade: SupervisorSeveridade;
  problema: string;
  regra: string;
  sugestao: string;
  autocorrigivel: boolean;
  detectadoEm: string | null;
  mudouEm: string | null;
};

export type SupervisorLeadMarca = {
  total: number;
  severidade: SupervisorSeveridade;
  checagens: string[];
};

export type SupervisorProblemas = {
  ligado: boolean;
  total: number;
  problemas: SupervisorProblema[];
  /** Mapa leadId -> marca, para destacar o lead no fluxograma. */
  porLead: Record<string, SupervisorLeadMarca>;
};

export type SupervisorChecagem = {
  checagem: string;
  titulo: string;
  abertos: number;
  severidade: SupervisorSeveridade;
};

export type SupervisorResumo = {
  ligado: boolean;
  autocorrecao: boolean;
  resumoIaLigado: boolean;
  checagensHoje: number;
  rodadasHoje: number;
  problemasAbertos: number;
  corrigidos: number;
  corrigidosAutomaticos: number;
  ultimaExecucao: string | null;
  porChecagem: SupervisorChecagem[];
  limites: Record<string, number>;
  resumoIa: string | null;
};

export type SupervisorCorrecao = {
  ok: boolean;
  corrigido: boolean;
  etapaNova: string | null;
  motivo: string | null;
  mensagem: string;
};

const SEVERIDADES: SupervisorSeveridade[] = ["INFO", "WARNING", "ERROR", "BLOCKING"];

const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
const num = (value: unknown): number => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};
const str = (value: unknown): string | null =>
  typeof value === "string" && value.length > 0 ? value : null;
const sev = (value: unknown): SupervisorSeveridade =>
  SEVERIDADES.includes(value as SupervisorSeveridade) ? (value as SupervisorSeveridade) : "WARNING";

/** Rótulos curtos em português para o selo do Flow. */
export const SUPERVISOR_SEVERIDADE_ROTULO: Record<SupervisorSeveridade, string> = {
  INFO: "Informação",
  WARNING: "Atenção",
  ERROR: "Erro",
  BLOCKING: "Urgente",
};

export function parseSupervisorProblemas(raw: unknown): SupervisorProblemas {
  const root = rec(raw);
  const lista = Array.isArray(root.problemas) ? root.problemas : [];
  const porLeadRaw = rec(root.por_lead);
  const porLead: Record<string, SupervisorLeadMarca> = {};
  for (const [leadId, value] of Object.entries(porLeadRaw)) {
    const marca = rec(value);
    porLead[leadId] = {
      total: num(marca.total),
      severidade: sev(marca.severidade),
      checagens: Array.isArray(marca.checagens) ? marca.checagens.map(String) : [],
    };
  }
  return {
    ligado: root.ligado === true,
    total: num(root.total),
    problemas: lista.map((item) => {
      const p = rec(item);
      return {
        id: String(p.id ?? ""),
        checagem: String(p.checagem ?? ""),
        titulo: String(p.titulo ?? ""),
        leadId: str(p.lead_id),
        refId: str(p.ref_id),
        severidade: sev(p.severidade),
        problema: String(p.problema ?? ""),
        regra: String(p.regra ?? ""),
        sugestao: String(p.sugestao ?? ""),
        autocorrigivel: p.autocorrigivel === true,
        detectadoEm: str(p.detectado_em),
        mudouEm: str(p.mudou_em),
      };
    }),
    porLead,
  };
}

export function parseSupervisorResumo(raw: unknown): SupervisorResumo {
  const r = rec(raw);
  const limitesRaw = rec(r.limites);
  const limites: Record<string, number> = {};
  for (const [chave, value] of Object.entries(limitesRaw)) limites[chave] = num(value);
  return {
    ligado: r.ligado === true,
    autocorrecao: r.autocorrecao === true,
    resumoIaLigado: r.resumo_ia_ligado === true,
    checagensHoje: num(r.checagens_hoje),
    rodadasHoje: num(r.rodadas_hoje),
    problemasAbertos: num(r.problemas_abertos),
    corrigidos: num(r.corrigidos),
    corrigidosAutomaticos: num(r.corrigidos_automaticos),
    ultimaExecucao: str(r.ultima_execucao),
    porChecagem: (Array.isArray(r.por_checagem) ? r.por_checagem : []).map((item) => {
      const c = rec(item);
      return {
        checagem: String(c.checagem ?? ""),
        titulo: String(c.titulo ?? ""),
        abertos: num(c.abertos),
        severidade: sev(c.severidade),
      };
    }),
    limites,
    resumoIa: str(r.resumo_ia),
  };
}

export function parseSupervisorCorrecao(raw: unknown): SupervisorCorrecao {
  const r = rec(raw);
  return {
    ok: r.ok === true,
    corrigido: r.corrigido === true,
    etapaNova: str(r.etapa_nova),
    motivo: str(r.motivo),
    mensagem: String(r.mensagem ?? ""),
  };
}

/** Maior severidade de uma lista (para o selo do Flow). */
export function supervisorMaiorSeveridade(
  itens: Array<{ severidade: SupervisorSeveridade }>,
): SupervisorSeveridade | null {
  let melhor = -1;
  for (const item of itens) melhor = Math.max(melhor, SEVERIDADES.indexOf(item.severidade));
  return melhor < 0 ? null : SEVERIDADES[melhor];
}

const call = createRpcCaller("eva_supervisor_rpc_failed");

/** Problemas abertos; com `leadId`, só os desse lead (painel lateral do nó). */
export async function fetchSupervisorProblemas(
  empresaId: string,
  opts: { leadId?: string; checagem?: string; limite?: number } = {},
): Promise<SupervisorProblemas> {
  return parseSupervisorProblemas(
    await call("eva_supervisor_problemas", {
      p_empresa: empresaId,
      p_lead: opts.leadId ?? null,
      p_check: opts.checagem ?? null,
      p_limit: opts.limite ?? 200,
    }),
  );
}

export async function fetchSupervisorResumo(empresaId: string): Promise<SupervisorResumo> {
  return parseSupervisorResumo(await call("eva_supervisor_resumo", { p_empresa: empresaId }));
}

/** 1 clique: só funciona nos casos seguros; nos outros devolve `motivo: sem_correcao_segura`. */
export async function corrigirSupervisorProblema(problemaId: string): Promise<SupervisorCorrecao> {
  return parseSupervisorCorrecao(await call("eva_supervisor_corrigir", { p_problema: problemaId }));
}

export async function ignorarSupervisorProblema(
  problemaId: string,
  motivo: string,
): Promise<SupervisorCorrecao> {
  return parseSupervisorCorrecao(
    await call("eva_supervisor_ignorar", { p_problema: problemaId, p_motivo: motivo }),
  );
}

export async function ajustarSupervisorLimite(
  empresaId: string,
  chave: string,
  horas: number,
): Promise<void> {
  await call("eva_supervisor_limite_set", { p_empresa: empresaId, p_chave: chave, p_horas: horas });
}
