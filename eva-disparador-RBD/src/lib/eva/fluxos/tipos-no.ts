/**
 * Tipos e catálogos dos nós do fluxo (contrato fluxos-contrato.md, W1 a W6).
 * O formato do graph é { nodes, edges }; aqui só o `config` de cada tipo de nó.
 */
export type TipoNo =
  | "gatilho"
  | "agente"
  | "mensagem"
  | "espera"
  | "condicao"
  | "intencao"
  | "etapa_crm"
  | "financeiro"
  | "humano"
  | "vendedor"
  | "fim";

export const ROTULO_TIPO_NO: Record<TipoNo, string> = {
  gatilho: "Gatilho",
  agente: "Agente",
  mensagem: "Mensagem",
  espera: "Espera",
  condicao: "Condição",
  intencao: "Leitura da resposta",
  etapa_crm: "Etapa do funil",
  financeiro: "Financeiro",
  humano: "Atendimento humano",
  vendedor: "Vendedor",
  fim: "Fim",
};

export type FlowNode = {
  id: string;
  type: TipoNo;
  label: string;
  position: { x: number; y: number };
  config: Record<string, unknown>;
};
export type FlowEdge = { id: string; source: string; target: string; condition?: string };
export type FlowGraph = { nodes: FlowNode[]; edges: FlowEdge[] };
export type TipoFluxo = "SISTEMA" | "CUSTOM";

/**
 * Liga um nó de fluxo SISTEMA à configuração real que já existe. A W4 grava este
 * objeto em `config.binding` ao gerar o grafo; sem binding o nó só vive no graph.
 */
export type Binding =
  | { kind: "followup_passo"; lista: "lead" | "proposta"; indice: number }
  | { kind: "followup_texto"; touch_kind: TouchKind; step: number }
  | { kind: "regua_dias"; campo: "suspend_after_days" | "warn_days_before" }
  | { kind: "regua_texto"; template_key: ReguaTemplateKey };

export type TouchKind =
  | "lead_no_reply"
  | "proposal_pending"
  | "signup_incomplete"
  | "payment_abandoned";
export type ReguaTemplateKey =
  | "dunning.D_MINUS_3"
  | "dunning.D0"
  | "dunning.D_PLUS_1"
  | "dunning.D_PLUS_3"
  | "dunning.PRE_SUSPENSION"
  | "retention.offer";

export const EVENTOS_GATILHO = [
  { valor: "lead_novo", rotulo: "Lead novo" },
  { valor: "resposta_recebida", rotulo: "Cliente respondeu" },
  { valor: "sem_resposta_horas", rotulo: "Sem resposta por algumas horas" },
  { valor: "link_gerado_nao_pago", rotulo: "Link gerado e ainda não pago" },
  { valor: "pagamento_confirmado", rotulo: "Pagamento confirmado" },
  { valor: "vencimento_proximo", rotulo: "Vencimento próximo" },
  { valor: "em_atraso_dias", rotulo: "Em atraso há alguns dias" },
  { valor: "cadastro_portal_concluido", rotulo: "Cadastro no portal concluído" },
  { valor: "consulta_gratis_liberada", rotulo: "Consulta grátis liberada" },
  { valor: "consulta_solicitada", rotulo: "Pedido de consulta" },
  { valor: "consulta_concluida", rotulo: "Consulta concluída" },
  { valor: "cancelado", rotulo: "Cliente cancelado" },
  { valor: "lead.perfil.changed", rotulo: "Perfil do lead mudou" },
  { valor: "crm.stage.deadline_exceeded", rotulo: "Passou do prazo da etapa" },
  { valor: "billing.nonpayment.cancelled", rotulo: "Cancelado por falta de pagamento" },
  { valor: "billing.nonpayment.suspended", rotulo: "Suspenso por falta de pagamento" },
  { valor: "troca_numero", rotulo: "Troca de número concluída" },
  { valor: "fora_horario", rotulo: "Mensagem fora do horário" },
  { valor: "pix_vencido", rotulo: "PIX vencido" },
  { valor: "manual", rotulo: "Início manual" },
] as const;

/** Eventos que pedem um número (horas ou dias). */
export const EVENTO_COM_NUMERO: Record<string, { campo: "horas" | "dias"; rotulo: string }> = {
  sem_resposta_horas: { campo: "horas", rotulo: "Horas sem resposta" },
  em_atraso_dias: { campo: "dias", rotulo: "Dias de atraso" },
  vencimento_proximo: { campo: "dias", rotulo: "Dias antes do vencimento" },
};

export const PORTAS_DE_ENTRADA = [
  { valor: "entrada_disparo", rotulo: "Disparo de campanha", pronta: true },
  { valor: "entrada_whatsapp", rotulo: "WhatsApp recebido", pronta: true },
  { valor: "entrada_instagram", rotulo: "Instagram (DM ou comentário)", pronta: false },
  { valor: "entrada_facebook", rotulo: "Facebook (DM ou comentário)", pronta: false },
  { valor: "entrada_lead_ads", rotulo: "Formulário Meta Lead Ads", pronta: true },
  { valor: "entrada_google_ads", rotulo: "Google Ads", pronta: false },
  { valor: "entrada_site", rotulo: "Site ou landing page", pronta: true },
  { valor: "entrada_indicacao", rotulo: "Indicação", pronta: true },
  { valor: "entrada_importacao", rotulo: "Importação (LSX ou Base de Leads)", pronta: true },
  { valor: "entrada_revenda", rotulo: "Revenda ou franquia", pronta: true },
  { valor: "entrada_vendedor", rotulo: "Cadastro do vendedor", pronta: true },
  { valor: "entrada_email", rotulo: "E-mail", pronta: false },
] as const;

export const ACOES_FINANCEIRO = [
  {
    valor: "gerar_link_pagamento",
    rotulo: "Gerar link de pagamento",
    ajuda: "Cria a cobrança no gateway e devolve o link para o cliente pagar.",
  },
  {
    valor: "segunda_via",
    rotulo: "Enviar segunda via",
    ajuda: "Reenvia a cobrança em aberto, com desconto da régua se houver.",
  },
  {
    valor: "suspender",
    rotulo: "Suspender acesso",
    ajuda: "Pausa o atendimento do cliente por falta de pagamento.",
  },
  {
    valor: "reativar",
    rotulo: "Reativar acesso",
    ajuda: "Libera de novo o atendimento depois do pagamento.",
  },
] as const;

export const CAMPOS_CONDICAO = [
  { valor: "status_cliente", rotulo: "Situação do cliente" },
  { valor: "etapa", rotulo: "Etapa do funil" },
  { valor: "produto", rotulo: "Produto" },
  { valor: "vidas", rotulo: "Quantidade de vidas" },
  { valor: "respondeu", rotulo: "Respondeu" },
  { valor: "pagou", rotulo: "Pagou" },
  { valor: "nota", rotulo: "Nota da pesquisa (0 a 10)" },
  { valor: "consultou", rotulo: "Fez a consulta" },
  { valor: "motivo_cancelamento", rotulo: "Motivo do cancelamento" },
  { valor: "publico", rotulo: "Público do lead" },
  { valor: "porte", rotulo: "Porte (MEI ou empresa)" },
  { valor: "tipo_cliente", rotulo: "Tipo de cliente" },
  { valor: "origem_campanha", rotulo: "Campanha de origem" },
] as const;

export const PAPEIS_AGENTE = [
  { valor: "venda", rotulo: "Venda" },
  { valor: "suporte", rotulo: "Suporte" },
  { valor: "pos_venda", rotulo: "Pós-venda" },
] as const;

export const OPERADORES = [
  { valor: "igual", rotulo: "é igual a" },
  { valor: "diferente", rotulo: "é diferente de" },
  { valor: "maior_igual", rotulo: "é maior ou igual a" },
  { valor: "menor", rotulo: "é menor que" },
] as const;

export const RESULTADOS_FIM = [
  { valor: "ganho", rotulo: "Ganho" },
  { valor: "perdido", rotulo: "Perdido" },
  { valor: "concluido", rotulo: "Concluído" },
] as const;

export const VARIAVEIS_MENSAGEM = [
  { chave: "nome", exemplo: "Ana" },
  { chave: "produto", exemplo: "MobiMedical" },
  { chave: "link", exemplo: "https://pagar.exemplo/abc" },
  { chave: "plano", exemplo: "Plano mensal" },
  { chave: "valor", exemplo: "R$ 59,90" },
  { chave: "vencimento", exemplo: "05/11" },
] as const;

/** Quando o vendedor entra (padrão do dono, 26/10). Cada item liga/desliga e muda o número. */
export const CRITERIOS_VENDEDOR_BOOLEANOS = [
  { chave: "b2b_5_mais", rotulo: "Empresa com 5 ou mais vidas" },
  { chave: "pediu_humano", rotulo: "Cliente pediu para falar com uma pessoa" },
  { chave: "reclamacao", rotulo: "Reclamação ou insatisfação" },
  {
    chave: "revenda_franquia",
    rotulo: "Contato de revenda ou franquia (vai ao vendedor da unidade)",
  },
] as const;

export const CRITERIOS_VENDEDOR_NUMERICOS = [
  {
    chave: "objecao_voltas",
    antes: "Objeção sem solução depois de",
    depois: "voltas",
    padrao: 3,
    min: 1,
    max: 10,
    rotulo: "Voltas de objeção",
  },
  {
    chave: "link_nao_pago_horas",
    antes: "Link de pagamento não pago após a recuperação automática, em",
    depois: "horas",
    padrao: 48,
    min: 1,
    max: 720,
    rotulo: "Horas com link não pago",
  },
  {
    chave: "voltou_vezes",
    antes: "Cliente que voltou",
    depois: "vezes sem fechar",
    padrao: 3,
    min: 2,
    max: 20,
    rotulo: "Vezes que voltou",
  },
  {
    chave: "anual_familia_vidas",
    antes: "Plano anual ou família com",
    depois: "ou mais vidas",
    padrao: 4,
    min: 2,
    max: 100,
    rotulo: "Vidas do plano anual ou família",
  },
] as const;

/** Padrões já marcados. Anual/família nasce desligado. */
export const CRITERIOS_PADRAO_VENDEDOR: Record<string, unknown> = {
  b2b_5_mais: true,
  pediu_humano: true,
  reclamacao: true,
  revenda_franquia: true,
  objecao_voltas: 3,
  link_nao_pago_horas: 48,
  voltou_vezes: 3,
};

/** Completa um nó novo com os padrões do tipo. Nó que já tem configuração não muda. */
export function aplicarPadroes(
  tipo: TipoNo,
  config: Record<string, unknown>,
): Record<string, unknown> {
  if (tipo !== "vendedor") return config;
  return {
    sla_horas: 2,
    sla_acao: "volta_eva",
    ...config,
    criterios: config.criterios ?? { ...CRITERIOS_PADRAO_VENDEDOR },
  };
}
