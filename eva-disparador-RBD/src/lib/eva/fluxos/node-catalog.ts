import {
  Bot,
  Clock,
  Flag,
  GitFork,
  Handshake,
  Kanban,
  MessageSquareText,
  Search,
  UserRound,
  Wallet,
  Zap,
  type LucideIcon,
} from "lucide-react";
import type {
  FlowRegraKey,
  FluxoCondicaoCampo,
  FluxoCondicaoOperador,
  FluxoFimResultado,
  FluxoFinanceiroAcao,
  FluxoGatilhoEvento,
  FluxoGraphNode,
  FluxoNodeConfigMap,
  FluxoNodeType,
} from "./types";

/**
 * Catálogo visual dos nós: ícone, cor, nome em PT-BR, configuração padrão e o resumo que
 * aparece dentro do nó. É a fonte única da paleta, do canvas e do painel lateral.
 */
export type FluxoNodeStyle = {
  /** Token de cor do tipo (`--fx-agente`), usado como `var(--fx-agente)` em setas e minimapa. */
  cor: string;
};

export type FluxoNodeCatalogEntry<T extends FluxoNodeType = FluxoNodeType> = {
  type: T;
  label: string;
  descricao: string;
  Icon: LucideIcon;
  style: FluxoNodeStyle;
  /** Verdadeiro para nós que, em produção, geram efeito externo. */
  efeitoExterno: boolean;
  defaultConfig: () => FluxoNodeConfigMap[T];
  resumo: (config: FluxoNodeConfigMap[T]) => string;
};

export const GATILHO_EVENTO_LABEL: Record<FluxoGatilhoEvento, string> = {
  lead_novo: "Lead novo",
  resposta_recebida: "Resposta recebida",
  sem_resposta_horas: "Sem resposta por horas",
  link_gerado_nao_pago: "Link gerado e não pago",
  pagamento_confirmado: "Pagamento confirmado",
  vencimento_proximo: "Vencimento próximo",
  em_atraso_dias: "Em atraso há dias",
  cadastro_portal_concluido: "Cadastro no portal concluído",
  consulta_gratis_liberada: "Consulta grátis liberada",
  consulta_solicitada: "Pedido de consulta",
  consulta_concluida: "Consulta concluída",
  cancelado: "Cancelado",
  "lead.perfil.changed": "Perfil do lead mudou",
  "crm.stage.deadline_exceeded": "Passou do prazo da etapa",
  "billing.nonpayment.cancelled": "Cancelado por falta de pagamento",
  "billing.nonpayment.suspended": "Suspenso por falta de pagamento",
  troca_numero: "Troca de número concluída",
  fora_horario: "Mensagem fora do horário",
  pix_vencido: "PIX vencido",
  manual: "Manual",
};

export const PAPEL_AGENTE_LABEL: Record<string, string> = {
  venda: "Venda",
  suporte: "Suporte",
  pos_venda: "Pós-venda",
};

export const CONDICAO_CAMPO_LABEL: Record<FluxoCondicaoCampo, string> = {
  status_cliente: "Status do cliente",
  etapa: "Etapa do funil",
  produto: "Produto",
  vidas: "Vidas",
  respondeu: "Respondeu",
  pagou: "Pagou",
  nota: "Nota da pesquisa",
  consultou: "Fez a consulta",
  motivo_cancelamento: "Motivo do cancelamento",
  publico: "Público do lead",
  porte: "Porte",
  tipo_cliente: "Tipo de cliente",
  origem_campanha: "Campanha de origem",
};

export const CONDICAO_OPERADOR_LABEL: Record<FluxoCondicaoOperador, string> = {
  igual: "é",
  diferente: "não é",
  maior: "maior que",
  menor: "menor que",
  maior_igual: "maior ou igual a",
  menor_igual: "menor ou igual a",
  contem: "contém",
};

export const FINANCEIRO_ACAO_LABEL: Record<FluxoFinanceiroAcao, string> = {
  gerar_link_pagamento: "Gerar link de pagamento",
  segunda_via: "Enviar segunda via",
  suspender: "Suspender acesso",
  reativar: "Reativar acesso",
};

export const FIM_RESULTADO_LABEL: Record<FluxoFimResultado, string> = {
  ganho: "Ganho",
  perdido: "Perdido",
  concluido: "Concluído",
};

function valorLegivel(valor: unknown) {
  if (typeof valor === "boolean") return valor ? "sim" : "não";
  return String(valor ?? "");
}

const entries: { [K in FluxoNodeType]: FluxoNodeCatalogEntry<K> } = {
  gatilho: {
    type: "gatilho",
    label: "Gatilho",
    descricao: "O que começa o fluxo",
    Icon: Zap,
    style: { cor: "--fx-gatilho" },
    efeitoExterno: false,
    defaultConfig: () => ({ event: "lead_novo" }),
    resumo: (config) => GATILHO_EVENTO_LABEL[config.event] ?? config.event,
  },
  agente: {
    type: "agente",
    label: "Agente",
    descricao: "Um agente da EVA conversa com o lead",
    Icon: Bot,
    style: { cor: "--fx-agente" },
    efeitoExterno: true,
    defaultConfig: () => ({ agent_id: null, objetivo: "" }),
    resumo: (config) =>
      config.modo === "eva"
        ? `EVA escolhe: ${PAPEL_AGENTE_LABEL[config.papel ?? "venda"] ?? "Venda"}${config.objetivo ? " · " + config.objetivo : ""}`
        : config.agent_name
          ? `${config.agent_name}${config.objetivo ? " · " + config.objetivo : ""}`
          : config.objetivo || "Sem agente escolhido",
  },
  mensagem: {
    type: "mensagem",
    label: "Mensagem",
    descricao: "Envia um texto ou modelo pronto",
    Icon: MessageSquareText,
    style: { cor: "--fx-mensagem" },
    efeitoExterno: true,
    defaultConfig: () => ({ canal: "whatsapp", voz: false, texto: "" }),
    resumo: (config) => {
      const canal = config.canal === "email" ? "E-mail" : "WhatsApp";
      const corpo = config.template_key ? `modelo ${config.template_key}` : config.texto || "texto";
      return `${canal}${config.voz ? " com voz" : ""} · ${corpo}`;
    },
  },
  espera: {
    type: "espera",
    label: "Espera",
    descricao: "Aguarda horas ou dias",
    Icon: Clock,
    style: { cor: "--fx-espera" },
    efeitoExterno: false,
    defaultConfig: () => ({ horas: 24 }),
    resumo: (config) => {
      if (config.dias) return `${config.dias} ${config.dias === 1 ? "dia" : "dias"}`;
      const horas = config.horas ?? 0;
      return `${horas} ${horas === 1 ? "hora" : "horas"}`;
    },
  },
  condicao: {
    type: "condicao",
    label: "Condição",
    descricao: "Separa o caminho em sim e não",
    Icon: GitFork,
    style: { cor: "--fx-condicao" },
    efeitoExterno: false,
    defaultConfig: () => ({ campo: "pagou", operador: "igual", valor: true }),
    resumo: (config) =>
      `${CONDICAO_CAMPO_LABEL[config.campo] ?? config.campo} ${
        CONDICAO_OPERADOR_LABEL[config.operador] ?? config.operador
      } ${valorLegivel(config.valor)}`,
  },
  intencao: {
    type: "intencao",
    label: "Leitura da resposta",
    descricao: "Lê a resposta do cliente e segue: interesse, objeção, preço, humano ou SAIR",
    Icon: Search,
    style: { cor: "--fx-condicao" },
    efeitoExterno: false,
    defaultConfig: () => ({
      intencoes: ["interesse", "objecao", "preco", "humano", "sair"],
      aguardar_horas: 24,
    }),
    resumo: (config) => `Espera a resposta até ${config.aguardar_horas ?? 24} h`,
  },
  etapa_crm: {
    type: "etapa_crm",
    label: "Etapa do CRM",
    descricao: "Move o lead no funil",
    Icon: Kanban,
    style: { cor: "--fx-etapa_crm" },
    efeitoExterno: false,
    defaultConfig: () => ({ funnel_key: "" }),
    resumo: (config) => (config.funnel_key ? `Vai para ${config.funnel_key}` : "Etapa a definir"),
  },
  financeiro: {
    type: "financeiro",
    label: "Financeiro",
    descricao: "Link, segunda via, suspender ou reativar",
    Icon: Wallet,
    style: { cor: "--fx-financeiro" },
    efeitoExterno: true,
    defaultConfig: () => ({ acao: "gerar_link_pagamento" }),
    resumo: (config) => FINANCEIRO_ACAO_LABEL[config.acao] ?? config.acao,
  },
  humano: {
    type: "humano",
    label: "Humano",
    descricao: "Passa para uma pessoa com resumo",
    Icon: UserRound,
    style: { cor: "--fx-humano" },
    efeitoExterno: false,
    defaultConfig: () => ({ fila: "vendas" }),
    resumo: (config) =>
      config.vendedor ? `Vendedor ${config.vendedor}` : `Fila ${config.fila ?? "geral"}`,
  },
  vendedor: {
    type: "vendedor",
    label: "Vendedor",
    descricao: "Pessoa pré-monta a proposta; o cliente paga no portal",
    Icon: Handshake,
    style: { cor: "--fx-vendedor" },
    efeitoExterno: false,
    defaultConfig: () => ({
      criterios: {
        vidas_minimas: 5,
        pediu_humano: true,
        objecoes_maximas: 3,
        valor_minimo_cents: null,
        proposta_parada_horas: 24,
        lead_de_revenda: true,
      },
      sla_horas: 2,
      ao_estourar_sla: "volta_para_eva",
      responsavel: null,
      comissao_percentual: null,
    }),
    resumo: (config) =>
      `${config.responsavel ?? "Vendedor da unidade"} · SLA ${config.sla_horas}h · ${
        config.criterios.vidas_minimas
      }+ vidas`,
  },
  fim: {
    type: "fim",
    label: "Fim",
    descricao: "Encerra: ganho, perdido ou concluído",
    Icon: Flag,
    style: { cor: "--fx-fim" },
    efeitoExterno: false,
    defaultConfig: () => ({ resultado: "concluido" }),
    resumo: (config) => FIM_RESULTADO_LABEL[config.resultado] ?? config.resultado,
  },
};

export const FLUXO_NODE_CATALOG = entries;

/** Ordem da paleta: do começo ao fim de um fluxo. */
export const FLUXO_PALETTE_ORDER: readonly FluxoNodeType[] = [
  "gatilho",
  "agente",
  "mensagem",
  "espera",
  "condicao",
  "intencao",
  "etapa_crm",
  "financeiro",
  "vendedor",
  "humano",
  "fim",
];

/** Regras que todo nó de um tipo carrega, mesmo sem declarar. O nó só mostra; a fonte é o banco. */
export const REGRAS_POR_TIPO: Partial<Record<FluxoNodeType, readonly FlowRegraKey[]>> = {
  mensagem: ["janela_envio", "optout_todos_chips", "cancelado_nao_recebe", "limite_por_chip"],
  agente: ["janela_envio", "optout_todos_chips", "cancelado_nao_recebe", "b2b_5_vidas_humano"],
  financeiro: ["isentos_nao_cobrados", "tabela_unica", "carencia_10_dias", "idempotencia"],
  vendedor: ["vendedor_so_premonta", "b2b_5_vidas_humano"],
  etapa_crm: ["idempotencia"],
};

/** Regras visíveis num nó: as do tipo mais as declaradas no próprio nó, sem repetição. */
export function regrasDoNo(node: Pick<FluxoGraphNode, "type" | "regras">): FlowRegraKey[] {
  const base = REGRAS_POR_TIPO[node.type] ?? [];
  return [...new Set([...base, ...(node.regras ?? [])])];
}

export function getNodeCatalog<T extends FluxoNodeType>(type: T): FluxoNodeCatalogEntry<T> {
  return entries[type];
}

export function resumoDoNo(node: FluxoGraphNode): string {
  const entry = entries[node.type] as FluxoNodeCatalogEntry;
  return entry.resumo(node.config as never);
}

let seq = 0;
export function novoIdDeNo(type: FluxoNodeType) {
  seq += 1;
  return `${type}-${Date.now().toString(36)}-${seq}`;
}

export function criarNo<T extends FluxoNodeType>(
  type: T,
  position: { x: number; y: number },
  overrides: Partial<Omit<FluxoGraphNode<T>, "type">> = {},
): FluxoGraphNode<T> {
  const entry = entries[type];
  return {
    id: overrides.id ?? novoIdDeNo(type),
    type,
    label: overrides.label ?? entry.label,
    position,
    config: overrides.config ?? entry.defaultConfig(),
  };
}
