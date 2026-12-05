import type {
  FluxoClienteNoNo,
  FluxoResultados,
  FluxoContagens,
  FluxoExecucao,
  FluxoGraph,
  FluxoResumo,
  FluxoVersao,
  SupervisorProblema,
} from "./types";

/**
 * Dados de exemplo dos três Flows "SISTEMA" (Venda, Pós-venda, Cobrança), no formato do contrato.
 * A W4 gera estes grafos a partir do que já existe; até lá a tela usa estes, atrás do adaptador.
 */
export const EMPRESA_EXEMPLO = "empresa-exemplo";
const CRIADO = "2026-10-26T18:00:00.000Z";

const X = (col: number) => 40 + col * 300;
const Y0 = 140;

export const GRAFO_VENDA: FluxoGraph = {
  trilhos: [
    { key: "venda", label: "Venda", x: 0, width: 1850 },
    { key: "clientes", label: "Clientes", x: 1850, width: 640 },
  ],
  nodes: [
    {
      id: "gatilho",
      type: "gatilho",
      label: "Lead novo",
      position: { x: X(0), y: Y0 },
      config: { event: "lead_novo", params: { origens: ["disparo", "anuncio", "site"] } },
      trilho: "venda",
    },
    {
      id: "agente-venda",
      type: "agente",
      label: "Agente de venda",
      position: { x: X(1), y: Y0 },
      config: {
        agent_id: "agente-venda",
        objetivo: "Qualificar e apresentar o plano",
        modo: "eva",
        papel: "venda",
      },
      trilho: "venda",
    },
    {
      id: "cond-b2b",
      type: "condicao",
      label: "5 ou mais vidas?",
      position: { x: X(2), y: Y0 },
      config: { campo: "vidas", operador: "maior", valor: 4 },
      regras: ["b2b_5_vidas_humano"],
      trilho: "venda",
    },
    {
      id: "vendedor",
      type: "vendedor",
      label: "Com vendedor",
      position: { x: X(3), y: Y0 - 170 },
      config: {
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
        comissao_percentual: 30,
      },
      trilho: "venda",
    },
    {
      id: "etapa-proposta",
      type: "etapa_crm",
      label: "Proposta",
      position: { x: X(3), y: Y0 },
      config: { funnel_key: "proposta" },
      trilho: "venda",
    },
    {
      id: "link",
      type: "financeiro",
      label: "Link de pagamento",
      position: { x: X(4), y: Y0 },
      config: { acao: "gerar_link_pagamento" },
      regras: ["fidelidade_12_meses"],
      trilho: "venda",
    },
    {
      id: "cond-pagou",
      type: "condicao",
      label: "Pagou?",
      position: { x: X(5), y: Y0 },
      config: { campo: "pagou", operador: "igual", valor: true },
      trilho: "venda",
    },
    {
      id: "ativa-lsx",
      type: "etapa_crm",
      label: "Ativa na LSX",
      position: { x: X(6), y: Y0 - 120 },
      config: { funnel_key: "cliente_ativo" },
      regras: ["primeira_consulta_gratis"],
      trilho: "clientes",
    },
    {
      id: "boas-vindas",
      type: "mensagem",
      label: "Boas-vindas",
      position: { x: X(7), y: Y0 - 120 },
      config: { template_key: "boas_vindas", canal: "whatsapp", voz: false },
      trilho: "clientes",
    },
    {
      id: "fim-ganho",
      type: "fim",
      label: "Cliente ativo",
      position: { x: X(8), y: Y0 - 120 },
      config: { resultado: "ganho" },
      trilho: "clientes",
    },
    {
      id: "espera-1h",
      type: "espera",
      label: "Espera 1 hora",
      position: { x: X(5), y: Y0 + 190 },
      config: { horas: 1 },
      trilho: "venda",
    },
    {
      id: "followup-1",
      type: "mensagem",
      label: "Follow-up 1h",
      position: { x: X(4), y: Y0 + 190 },
      config: { template_key: "followup_1h", canal: "whatsapp", voz: false },
      trilho: "venda",
    },
    {
      id: "espera-24h",
      type: "espera",
      label: "Espera 24 horas",
      position: { x: X(3), y: Y0 + 190 },
      config: { horas: 24 },
      trilho: "venda",
    },
    {
      id: "followup-2",
      type: "mensagem",
      label: "Follow-up 24h",
      position: { x: X(2), y: Y0 + 190 },
      config: { template_key: "followup_24h", canal: "whatsapp", voz: false },
      trilho: "venda",
    },
    {
      id: "espera-72h",
      type: "espera",
      label: "Espera 72 horas",
      position: { x: X(1), y: Y0 + 190 },
      config: { horas: 72 },
      trilho: "venda",
    },
    {
      id: "followup-3",
      type: "mensagem",
      label: "Follow-up 72h",
      position: { x: X(1), y: Y0 + 360 },
      config: { template_key: "followup_72h", canal: "whatsapp", voz: true },
      trilho: "venda",
    },
    {
      id: "fim-perdido",
      type: "fim",
      label: "Sem resposta",
      position: { x: X(2), y: Y0 + 360 },
      config: { resultado: "perdido" },
      trilho: "venda",
    },
  ],
  edges: [
    { id: "e1", source: "gatilho", target: "agente-venda" },
    { id: "e2", source: "agente-venda", target: "cond-b2b" },
    { id: "e3", source: "cond-b2b", target: "vendedor", condition: "sim" },
    { id: "e4", source: "cond-b2b", target: "etapa-proposta", condition: "nao" },
    { id: "e5", source: "vendedor", target: "link" },
    { id: "e6", source: "etapa-proposta", target: "link" },
    { id: "e7", source: "link", target: "cond-pagou" },
    { id: "e8", source: "cond-pagou", target: "ativa-lsx", condition: "sim" },
    { id: "e9", source: "ativa-lsx", target: "boas-vindas" },
    { id: "e10", source: "boas-vindas", target: "fim-ganho" },
    { id: "e11", source: "cond-pagou", target: "espera-1h", condition: "nao" },
    { id: "e12", source: "espera-1h", target: "followup-1" },
    { id: "e13", source: "followup-1", target: "espera-24h" },
    { id: "e14", source: "espera-24h", target: "followup-2" },
    { id: "e15", source: "followup-2", target: "espera-72h" },
    { id: "e16", source: "espera-72h", target: "followup-3" },
    { id: "e17", source: "followup-3", target: "fim-perdido" },
  ],
};

export const GRAFO_POS_VENDA: FluxoGraph = {
  nodes: [
    {
      id: "gatilho",
      type: "gatilho",
      label: "Consulta concluída",
      position: { x: X(0), y: Y0 },
      config: { event: "consulta_concluida" },
    },
    {
      id: "espera",
      type: "espera",
      label: "Espera 2 horas",
      position: { x: X(1), y: Y0 },
      config: { horas: 2 },
    },
    {
      id: "satisfacao",
      type: "mensagem",
      label: "Pesquisa de satisfação",
      position: { x: X(2), y: Y0 },
      config: { template_key: "pos_consulta_satisfacao", canal: "whatsapp", voz: false },
    },
    {
      id: "cond-respondeu",
      type: "condicao",
      label: "Respondeu?",
      position: { x: X(3), y: Y0 },
      config: { campo: "respondeu", operador: "igual", valor: true },
    },
    {
      id: "indicacao",
      type: "mensagem",
      label: "Pedido de indicação",
      position: { x: X(4), y: Y0 - 110 },
      config: { template_key: "pos_consulta_indicacao", canal: "whatsapp", voz: false },
    },
    {
      id: "fim",
      type: "fim",
      label: "Concluído",
      position: { x: X(5), y: Y0 },
      config: { resultado: "concluido" },
    },
  ],
  edges: [
    { id: "e1", source: "gatilho", target: "espera" },
    { id: "e2", source: "espera", target: "satisfacao" },
    { id: "e3", source: "satisfacao", target: "cond-respondeu" },
    { id: "e4", source: "cond-respondeu", target: "indicacao", condition: "sim" },
    { id: "e5", source: "cond-respondeu", target: "fim", condition: "nao" },
    { id: "e6", source: "indicacao", target: "fim" },
  ],
};

export const GRAFO_COBRANCA: FluxoGraph = {
  trilhos: [
    { key: "clientes", label: "Clientes", x: 0, width: 1550 },
    { key: "encerrados", label: "Encerrados", x: 1550, width: 420 },
  ],
  nodes: [
    {
      id: "gatilho",
      type: "gatilho",
      label: "Vencimento próximo",
      position: { x: X(0), y: Y0 },
      config: { event: "vencimento_proximo", params: { dias_antes: 3 } },
      trilho: "clientes",
    },
    {
      id: "lembrete",
      type: "mensagem",
      label: "Lembrete de vencimento",
      position: { x: X(1), y: Y0 },
      config: { template_key: "cobranca_lembrete", canal: "whatsapp", voz: false },
      trilho: "clientes",
    },
    {
      id: "cond-pagou",
      type: "condicao",
      label: "Pagou?",
      position: { x: X(2), y: Y0 },
      config: { campo: "pagou", operador: "igual", valor: true },
      trilho: "clientes",
    },
    {
      id: "segunda-via",
      type: "financeiro",
      label: "Segunda via",
      position: { x: X(3), y: Y0 + 150 },
      config: { acao: "segunda_via" },
      regras: ["carencia_10_dias"],
      trilho: "clientes",
    },
    {
      id: "espera-10d",
      type: "espera",
      label: "Carência de 10 dias",
      position: { x: X(4), y: Y0 + 150 },
      config: { dias: 10 },
      regras: ["carencia_10_dias"],
      trilho: "clientes",
    },
    {
      id: "suspender",
      type: "financeiro",
      label: "Suspender acesso",
      position: { x: X(5), y: Y0 + 150 },
      config: { acao: "suspender" },
      trilho: "encerrados",
    },
    {
      id: "fim-cancelado",
      type: "fim",
      label: "Cancelado",
      position: { x: X(6), y: Y0 + 150 },
      config: { resultado: "perdido" },
      regras: ["cancelado_perde_acesso", "cancelado_nao_recebe"],
      trilho: "encerrados",
    },
    {
      id: "fim-pago",
      type: "fim",
      label: "Em dia",
      position: { x: X(3), y: Y0 - 60 },
      config: { resultado: "concluido" },
      trilho: "clientes",
    },
  ],
  edges: [
    { id: "e1", source: "gatilho", target: "lembrete" },
    { id: "e2", source: "lembrete", target: "cond-pagou" },
    { id: "e3", source: "cond-pagou", target: "fim-pago", condition: "sim" },
    { id: "e4", source: "cond-pagou", target: "segunda-via", condition: "nao" },
    { id: "e5", source: "segunda-via", target: "espera-10d" },
    { id: "e6", source: "espera-10d", target: "suspender" },
    { id: "e7", source: "suspender", target: "fim-cancelado" },
  ],
};

export const FLUXOS_EXEMPLO: FluxoResumo[] = [
  {
    id: "flow-venda",
    empresa_id: EMPRESA_EXEMPLO,
    product_key: "mobimedical",
    name: "Venda MobiMedical",
    kind: "SISTEMA",
    status: "PUBLICADO",
    current_version_id: "v-venda-3",
    created_by: null,
    created_at: CRIADO,
  },
  {
    id: "flow-pos-venda",
    empresa_id: EMPRESA_EXEMPLO,
    product_key: "mobimedical",
    name: "Pós-consulta",
    kind: "SISTEMA",
    status: "PUBLICADO",
    current_version_id: "v-pos-1",
    created_by: null,
    created_at: CRIADO,
  },
  {
    id: "flow-cobranca",
    empresa_id: EMPRESA_EXEMPLO,
    product_key: "mobimedical",
    name: "Cobrança e carência",
    kind: "SISTEMA",
    status: "PAUSADO",
    current_version_id: "v-cob-2",
    created_by: null,
    created_at: CRIADO,
  },
];

export const VERSOES_EXEMPLO: FluxoVersao[] = [
  {
    id: "v-venda-1",
    flow_id: "flow-venda",
    version: 1,
    graph: GRAFO_VENDA,
    note: "Primeira versão, gerada do que já existia",
    created_by: null,
    created_at: "2026-10-20T12:00:00.000Z",
  },
  {
    id: "v-venda-2",
    flow_id: "flow-venda",
    version: 2,
    graph: GRAFO_VENDA,
    note: "Follow-up de 72h com voz",
    created_by: null,
    created_at: "2026-10-23T09:30:00.000Z",
  },
  {
    id: "v-venda-3",
    flow_id: "flow-venda",
    version: 3,
    graph: GRAFO_VENDA,
    note: "Vendedor para 5 ou mais vidas",
    created_by: null,
    created_at: CRIADO,
  },
  {
    id: "v-pos-1",
    flow_id: "flow-pos-venda",
    version: 1,
    graph: GRAFO_POS_VENDA,
    note: null,
    created_by: null,
    created_at: CRIADO,
  },
  {
    id: "v-cob-1",
    flow_id: "flow-cobranca",
    version: 1,
    graph: GRAFO_COBRANCA,
    note: "Régua de cobrança",
    created_by: null,
    created_at: "2026-10-22T08:00:00.000Z",
  },
  {
    id: "v-cob-2",
    flow_id: "flow-cobranca",
    version: 2,
    graph: GRAFO_COBRANCA,
    note: "Carência de 10 dias",
    created_by: null,
    created_at: CRIADO,
  },
];

const CONTAGENS: Record<string, FluxoContagens["nodes"]> = {
  "flow-venda": {
    gatilho: { leads: 48 },
    "agente-venda": { leads: 31 },
    "cond-b2b": { leads: 0 },
    vendedor: { leads: 3 },
    "etapa-proposta": { leads: 12 },
    link: { leads: 9 },
    "cond-pagou": { leads: 0 },
    "ativa-lsx": { leads: 2 },
    "boas-vindas": { leads: 1 },
    "fim-ganho": { leads: 14 },
    "espera-1h": { leads: 4 },
    "followup-1": { leads: 2 },
    "espera-24h": { leads: 5 },
    "followup-2": { leads: 1 },
    "espera-72h": { leads: 6 },
    "followup-3": { leads: 2 },
    "fim-perdido": { leads: 11 },
  },
  "flow-pos-venda": {
    gatilho: { leads: 6 },
    espera: { leads: 3 },
    satisfacao: { leads: 2 },
    "cond-respondeu": { leads: 0 },
    indicacao: { leads: 1 },
    fim: { leads: 22 },
  },
  "flow-cobranca": {
    gatilho: { leads: 9 },
    lembrete: { leads: 4 },
    "cond-pagou": { leads: 0 },
    "fim-pago": { leads: 27 },
    "segunda-via": { leads: 2 },
    "espera-10d": { leads: 3 },
    suspender: { leads: 1 },
    "fim-cancelado": { leads: 2 },
  },
};

export function contagensExemplo(flowId: string, graph: FluxoGraph): FluxoContagens {
  const nodes =
    CONTAGENS[flowId] ?? Object.fromEntries(graph.nodes.map((n) => [n.id, { leads: 0 }]));
  const edges: FluxoContagens["edges"] = {};
  for (const edge of graph.edges) {
    const origem = nodes[edge.source]?.leads ?? 0;
    const destino = nodes[edge.target]?.leads ?? 0;
    const total = origem + destino;
    edges[edge.id] = {
      total,
      conversao: total ? Math.min(1, destino / Math.max(1, total)) : null,
    };
  }
  return { generated_at: new Date().toISOString(), nodes, edges };
}

export const EXECUCOES_EXEMPLO: FluxoExecucao[] = [
  {
    id: "run-1",
    flow_id: "flow-venda",
    flow_name: "Venda MobiMedical",
    lead_ref: "Lead #4821",
    status: "EM_ANDAMENTO",
    current_node_id: "espera-24h",
    current_node_label: "Espera 24 horas",
    started_at: "2026-10-26T14:10:00.000Z",
    updated_at: "2026-10-26T15:40:00.000Z",
  },
  {
    id: "run-2",
    flow_id: "flow-venda",
    flow_name: "Venda MobiMedical",
    lead_ref: "Lead #4817",
    status: "AGUARDANDO_HUMANO",
    current_node_id: "vendedor",
    current_node_label: "Com vendedor",
    started_at: "2026-10-26T11:05:00.000Z",
    updated_at: "2026-10-26T11:20:00.000Z",
  },
  {
    id: "run-3",
    flow_id: "flow-cobranca",
    flow_name: "Cobrança e carência",
    lead_ref: "Cliente #312",
    status: "CONCLUIDA",
    current_node_id: "fim-pago",
    current_node_label: "Em dia",
    started_at: "2026-10-25T08:00:00.000Z",
    updated_at: "2026-10-25T19:12:00.000Z",
  },
];

export const PROBLEMAS_EXEMPLO: SupervisorProblema[] = [
  {
    id: "prob-1",
    flow_id: "flow-venda",
    node_id: "vendedor",
    lead_ref: "Lead #4817",
    tipo: "sla_vendedor",
    descricao: "Está com o vendedor há 6 horas; o prazo é de 2 horas úteis.",
    sugestao: "Devolver para a EVA continuar o follow-up.",
    severidade: "alta",
    created_at: "2026-10-26T17:20:00.000Z",
  },
  {
    id: "prob-2",
    flow_id: "flow-venda",
    node_id: "espera-72h",
    lead_ref: "Lead #4790",
    tipo: "lead_parado",
    descricao: "Parado nesta espera há 5 dias, acima do limite do nó.",
    sugestao: "Encerrar como sem resposta.",
    severidade: "media",
    created_at: "2026-10-26T16:00:00.000Z",
  },
  {
    id: "prob-3",
    flow_id: "flow-cobranca",
    node_id: "segunda-via",
    lead_ref: "Cliente #298",
    tipo: "cobranca_para_isento",
    descricao: "Cliente em CORTESIA recebeu uma segunda via.",
    sugestao: "Cancelar a cobrança e marcar o cliente como isento.",
    severidade: "alta",
    created_at: "2026-10-26T15:00:00.000Z",
  },
];

export const RESULTADOS_EXEMPLO: Record<string, FluxoResultados> = {
  "flow-venda": {
    periodo_dias: 30,
    entradas: 412,
    vendas: 61,
    receita_cents: 243_390,
    custo_ia_cents: 1_870,
    tempo_medio_venda_horas: 31,
  },
  "flow-pos-venda": {
    periodo_dias: 30,
    entradas: 96,
    vendas: 0,
    receita_cents: 0,
    custo_ia_cents: 240,
    tempo_medio_venda_horas: null,
  },
  "flow-cobranca": {
    periodo_dias: 30,
    entradas: 58,
    vendas: 44,
    receita_cents: 175_560,
    custo_ia_cents: 110,
    tempo_medio_venda_horas: 52,
  },
};

const NOMES = ["Ana", "Bruno", "Carla", "Diego", "Elisa", "Fábio", "Gabriela", "Heitor", "Íris"];

export function clientesNoNoExemplo(flowId: string, nodeId: string): FluxoClienteNoNo[] {
  const total = CONTAGENS[flowId]?.[nodeId]?.leads ?? 0;
  return Array.from({ length: Math.min(total, 9) }, (_, i) => ({
    id: `cli-${nodeId}-${i + 1}`,
    nome: `${NOMES[i % NOMES.length]} (exemplo)`,
    status_cliente: i % 3 === 0 ? "PAGANTE" : "OPORTUNIDADE",
    desde: new Date(Date.now() - (i + 1) * 3_600_000 * 7).toISOString(),
    ficha_href: `/crm/clientes/cli-${nodeId}-${i + 1}`,
  }));
}
