/**
 * Fluxos e Agentes: tipos do contrato comum (W1 a W6, 26/10).
 * O `graph` é o que vai para `eva_flow_versions.graph`. Nada aqui depende do React Flow.
 */

export const FLUXO_NODE_TYPES = [
  "gatilho",
  "agente",
  "mensagem",
  "espera",
  "condicao",
  "intencao",
  "etapa_crm",
  "financeiro",
  "humano",
  "vendedor",
  "fim",
] as const;

export type FluxoNodeType = (typeof FLUXO_NODE_TYPES)[number];

export type FluxoGatilhoEvento =
  | "lead_novo"
  | "resposta_recebida"
  | "sem_resposta_horas"
  | "link_gerado_nao_pago"
  | "pagamento_confirmado"
  | "vencimento_proximo"
  | "em_atraso_dias"
  | "cadastro_portal_concluido"
  | "consulta_gratis_liberada"
  | "consulta_solicitada"
  | "consulta_concluida"
  | "cancelado"
  | "lead.perfil.changed"
  | "crm.stage.deadline_exceeded"
  | "billing.nonpayment.cancelled"
  | "billing.nonpayment.suspended"
  | "troca_numero"
  | "fora_horario"
  | "pix_vencido"
  | "manual";

export type FluxoCondicaoCampo =
  | "status_cliente"
  | "etapa"
  | "produto"
  | "vidas"
  | "respondeu"
  | "pagou"
  | "nota"
  | "consultou"
  | "motivo_cancelamento"
  | "publico"
  | "porte"
  | "tipo_cliente"
  | "origem_campanha";

export type FluxoCondicaoOperador =
  | "igual"
  | "diferente"
  | "maior"
  | "menor"
  | "maior_igual"
  | "menor_igual"
  | "contem";

export type FluxoFinanceiroAcao = "gerar_link_pagamento" | "segunda_via" | "suspender" | "reativar";

export type FluxoAgenteModo = "fixo" | "eva";
export type FluxoAgentePapel = "venda" | "suporte" | "pos_venda";

export type FluxoFimResultado = "ganho" | "perdido" | "concluido";

/** sim/nao nas condições; as saídas do nó vendedor (proposta_enviada, sla...) também viajam aqui. */
export type FluxoEdgeCondition = "sim" | "nao" | (string & {});

/** Configuração por tipo de nó, igual à tabela do contrato. */
export type FluxoNodeConfigMap = {
  gatilho: { event: FluxoGatilhoEvento; params?: Record<string, unknown> };
  /** modo 'eva': a Eva escolhe o agente pelo público do lead (papel obrigatório); sem modo = 'fixo'. */
  agente: {
    agent_id: string | null;
    agent_name?: string;
    objetivo: string;
    modo?: FluxoAgenteModo;
    papel?: FluxoAgentePapel;
  };
  mensagem: {
    template_key?: string;
    texto?: string;
    canal: "whatsapp" | "email";
    voz: boolean;
  };
  espera: { horas?: number; dias?: number };
  condicao: {
    campo: FluxoCondicaoCampo;
    operador: FluxoCondicaoOperador;
    valor: string | number | boolean;
  };
  /** Lê a próxima resposta do cliente (regra primeiro, IA só se precisar) e segue pela saída da intenção. */
  intencao: {
    intencoes?: Array<"interesse" | "objecao" | "preco" | "humano" | "sair">;
    aguardar_horas?: number;
  };
  etapa_crm: { funnel_key: string };
  financeiro: { acao: FluxoFinanceiroAcao };
  humano: { fila?: string; vendedor?: string };
  /** Vendedor humano dentro do Flow: critérios de entrada, SLA e o que mostrar. */
  vendedor: {
    criterios: {
      vidas_minimas: number;
      pediu_humano: boolean;
      objecoes_maximas: number;
      valor_minimo_cents: number | null;
      proposta_parada_horas: number | null;
      lead_de_revenda: boolean;
    };
    sla_horas: number;
    ao_estourar_sla: "volta_para_eva" | "sobe_para_diretoria";
    responsavel: string | null;
    comissao_percentual: number | null;
  };
  fim: { resultado: FluxoFimResultado };
};

/** Regras de negócio do Flow: cada uma fica declarada no nó em que vale. */
export const FLOW_REGRAS = {
  cancelado_nao_recebe: {
    titulo: "CANCELADO não recebe nada",
    explicacao: "Cliente cancelado não recebe mensagem, cobrança nem ligação por este passo.",
  },
  isentos_nao_cobrados: {
    titulo: "CORTESIA, DEGUSTAÇÃO e DEPENDENTE não são cobrados",
    explicacao: "Quem está em cortesia, degustação ou é dependente nunca recebe cobrança aqui.",
  },
  primeira_consulta_gratis: {
    titulo: "1ª consulta grátis na degustação",
    explicacao:
      "Na degustação a primeira consulta é grátis e vai para a LSX marcada como degustação.",
  },
  vendedor_so_premonta: {
    titulo: "O vendedor só pré-monta",
    explicacao: "O vendedor prepara a proposta; quem paga é o cliente, no portal.",
  },
  fidelidade_12_meses: {
    titulo: "Fidelidade de 12 meses, multa de 30%",
    explicacao:
      "Contrato com 12 meses de fidelidade e multa de 30%, dispensável com motivo registrado.",
  },
  carencia_10_dias: {
    titulo: "Carência de 10 dias, depois suspende",
    explicacao: "Depois do vencimento há 10 dias de carência; só então o acesso é suspenso.",
  },
  cancelado_perde_acesso: {
    titulo: "Cancelado perde o acesso na hora",
    explicacao: "Ao cancelar, o acesso ao portal e à LSX é encerrado imediatamente.",
  },
  cortesia_30_dias: {
    titulo: "Cortesia dura 30 dias",
    explicacao: "A cortesia vale por 30 dias; depois o cliente precisa pagar ou é encerrado.",
  },
  tabela_unica: {
    titulo: "Tabela de preços única",
    explicacao: "Um preço só, com desconto para PAGANTE e DEPENDENTE. Nenhum passo inventa preço.",
  },
  janela_envio: {
    titulo: "Envio só das 8h às 20h",
    explicacao: "Mensagens fora da janela esperam até as 8h do dia seguinte.",
  },
  optout_todos_chips: {
    titulo: "SAIR vale em todos os chips",
    explicacao: "Quem pediu para sair não recebe mais mensagem de nenhum número da EVA.",
  },
  b2b_5_vidas_humano: {
    titulo: "B2B com 5 ou mais vidas vai para humano",
    explicacao: "Empresas com 5 vidas ou mais são atendidas por um vendedor, não pela EVA sozinha.",
  },
  limite_por_chip: {
    titulo: "Limite de envios por chip",
    explicacao: "Cada número tem um limite diário; o excedente espera o próximo dia.",
  },
  idempotencia: {
    titulo: "Nunca repete a mesma ação",
    explicacao:
      "O mesmo passo para o mesmo lead só acontece uma vez, mesmo que o fluxo rode de novo.",
  },
} as const;

export type FlowRegraKey = keyof typeof FLOW_REGRAS;

export type FluxoNodeConfig<T extends FluxoNodeType = FluxoNodeType> = FluxoNodeConfigMap[T];

export type FluxoGraphNode<T extends FluxoNodeType = FluxoNodeType> = {
  id: string;
  type: T;
  label: string;
  position: { x: number; y: number };
  config: FluxoNodeConfigMap[T];
  /** Regras de negócio declaradas neste nó, além das que o tipo já traz. */
  regras?: FlowRegraKey[];
  /** Trilho (etapa do funil) em que o nó mora. */
  trilho?: string;
};

export type FluxoGraphEdge = {
  id: string;
  source: string;
  target: string;
  condition?: FluxoEdgeCondition;
};

/** Trilho = etapa do funil (#886) desenhada como faixa de fundo no fluxograma. */
export type FluxoTrilho = {
  key: string;
  label: string;
  x: number;
  width: number;
};

export type FluxoGraph = {
  nodes: FluxoGraphNode[];
  edges: FluxoGraphEdge[];
  trilhos?: FluxoTrilho[];
  /** Ajustes do fluxo inteiro; `sai_quando` = objetivos que tiram o lead do fluxo. */
  settings?: { sai_quando?: string[]; [chave: string]: unknown };
};

/** Problema achado pelo Agente Supervisor (W7, `eva_supervisor_problemas`). */
export type FluxoSeveridade = "alta" | "media" | "baixa";

export type SupervisorProblema = {
  id: string;
  flow_id: string | null;
  node_id: string | null;
  lead_ref: string;
  tipo: string;
  descricao: string;
  sugestao: string | null;
  severidade: FluxoSeveridade;
  created_at: string;
};

export type FluxoKind = "SISTEMA" | "CUSTOM";
export type FluxoStatus = "RASCUNHO" | "PUBLICADO" | "PAUSADO";

export type FluxoResumo = {
  id: string;
  empresa_id: string;
  product_key: string | null;
  name: string;
  kind: FluxoKind;
  status: FluxoStatus;
  current_version_id: string | null;
  created_by: string | null;
  created_at: string;
};

export type FluxoVersao = {
  id: string;
  flow_id: string;
  version: number;
  graph: FluxoGraph;
  note: string | null;
  created_by: string | null;
  created_at: string;
};

/** O que `eva_flow_get` devolve, já normalizado para a tela. */
export type FluxoDetalhe = {
  flow: FluxoResumo;
  versions: FluxoVersao[];
};

/** `eva_flow_live_counts`: leads em cada nó agora e conversão (0 a 1) em cada ligação. */
export type FluxoContagens = {
  generated_at: string;
  nodes: Record<string, { leads: number }>;
  edges: Record<string, { conversao: number | null; total: number }>;
};

export type FluxoSimulacaoPasso = {
  /** Horas acumuladas desde o gatilho até este passo (tempo previsto). */
  horas_acumuladas: number;
  ordem: number;
  node_id: string;
  type: FluxoNodeType;
  label: string;
  descricao: string;
  /** Se verdadeiro, em produção este passo teria efeito externo (mensagem, cobrança, LSX, voz). */
  efeito_externo: boolean;
};

export type FluxoLeadFicticio = {
  nome: string;
  status_cliente: string;
  etapa: string;
  produto: string;
  vidas: number;
  respondeu: boolean;
  pagou: boolean;
  nota?: number;
  consultou?: boolean;
  motivo_cancelamento?: string;
};

export type FluxoExecucaoStatus = "EM_ANDAMENTO" | "CONCLUIDA" | "AGUARDANDO_HUMANO" | "ERRO";

export type FluxoExecucao = {
  id: string;
  flow_id: string;
  flow_name: string;
  lead_ref: string;
  status: FluxoExecucaoStatus;
  current_node_id: string | null;
  current_node_label: string | null;
  started_at: string;
  updated_at: string;
};

export const FLUXO_STATUS_LABEL: Record<FluxoStatus, string> = {
  RASCUNHO: "Rascunho",
  PUBLICADO: "Publicado",
  PAUSADO: "Pausado",
};

export const FLUXO_KIND_LABEL: Record<FluxoKind, string> = {
  SISTEMA: "Sistema",
  CUSTOM: "Personalizado",
};

export const FLUXO_EXECUCAO_LABEL: Record<FluxoExecucaoStatus, string> = {
  EM_ANDAMENTO: "Em andamento",
  CONCLUIDA: "Concluída",
  AGUARDANDO_HUMANO: "Aguardando humano",
  ERRO: "Com erro",
};

/** Painel de resultados do Flow (item 18; RPC `eva_flow_results`, dados da W4). */
export type FluxoResultados = {
  periodo_dias: number;
  entradas: number;
  vendas: number;
  receita_cents: number;
  custo_ia_cents: number;
  tempo_medio_venda_horas: number | null;
};

/** Cliente parado num nó (item 19; RPC `eva_flow_node_leads`). */
export type FluxoClienteNoNo = {
  id: string;
  nome: string;
  status_cliente: string | null;
  desde: string;
  ficha_href: string | null;
};

/** Painel de um passo de mensagem (RPC `eva_flow_step_panel`, flag eva.flow_painel_passo). */
export type FluxoPainelPasso = {
  agora: number;
  enviadas: number;
  respondidas: number;
  sair: number;
  compraram: number;
};

/** Modelo pronto da galeria (RPC `eva_flow_templates`, flag eva.flow_galeria_modelos). */
export type FluxoModelo = {
  key: string;
  nome: string;
  categoria: string;
  /** O que o modelo faz e o resultado esperado. */
  objetivo: string;
  quandoUsar: string;
  /** Texto do gatilho (quando o Flow começa). */
  gatilho: string;
  mensagens: { id: string; label: string; texto: string }[];
  /** Travas declaradas no modelo (só WhatsApp validado, horário, SAIR...). */
  travas: string[];
};

/** Diferença entre duas versões (item 15). */
export type FluxoDiff = {
  nos_adicionados: FluxoGraphNode[];
  nos_removidos: FluxoGraphNode[];
  nos_alterados: { antes: FluxoGraphNode; depois: FluxoGraphNode }[];
  ligacoes_adicionadas: FluxoGraphEdge[];
  ligacoes_removidas: FluxoGraphEdge[];
};
