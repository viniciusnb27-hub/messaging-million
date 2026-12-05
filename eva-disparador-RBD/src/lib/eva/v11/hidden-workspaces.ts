import { hasEvaV11Flag, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

/**
 * Generic placeholder workspaces (OperatingDomainPages) that have no product use yet.
 * They stay out of every menu and their routes redirect to the closest real screen.
 * To bring one back, remove its path from this map; nothing else needs to change.
 * Franchise workspaces are intentionally not listed: they are the reseller surface.
 */
export const HIDDEN_PLACEHOLDER_WORKSPACES: Readonly<Record<string, string>> = {
  "/crm/propostas": "/crm/clientes",
  "/crm/parceiros": "/crm/clientes",
  "/crm/configuracoes": "/crm/clientes",
  "/pessoas": "/gestao/equipe",
  "/gestao/rh": "/gestao/equipe",
  "/gestao/estrategia": "/gestao",
  "/trabalho": "/gestao",
  "/trabalho/projetos": "/gestao",
  "/notificacoes": "/gestao",
  "/operacao/pos-venda": "/operacao",
  "/operacao/suporte": "/operacao",
  "/operacao/cobranca": "/operacao",
  "/operacao/handoffs": "/operacao",
  "/operacao/providers": "/operacao",
  "/juridico/licitacoes": "/gestao",
  "/governanca/contratos": "/governanca",
  "/governanca/dados": "/governanca",
  "/integracoes/notion": "/integracoes",
  // Trem 3 (fusão): a Gestão financeira virou a Visão financeira em /financeiro.
  "/financeiro/gestao": "/financeiro",
  // Trem 3: o BI executivo virou bloco no fim do DRE.
  "/gestao/bi": "/financeiro/dre",
  // Trem 3: Equipe e Revendas viraram uma tela de duas abas, em /gestao/equipe.
  "/gestao/revendas": "/gestao/equipe?aba=revendas",
  "/financeiro/treasury": "/financeiro",
  "/financeiro/cobranca": "/financeiro",
  "/financeiro/fornecedores": "/financeiro",
  "/financeiro/documentos": "/financeiro",
  "/financeiro/despesas": "/financeiro",
  "/financeiro/cartoes-adiantamentos": "/financeiro",
  "/financeiro/ativos": "/financeiro",
  "/financeiro/rateios": "/financeiro",
  "/financeiro/contabilidade": "/financeiro",
  // Decisão do dono de 26/10 (item 12): Segurança (incidentes e preservação de evidência) sem uso (tabelas vazias).
  "/governanca/seguranca": "/empresa",
  // Decisão do dono de 26/10 (item 14, limpeza do menu da Diretoria): telas sem uso ou técnicas
  // saem do menu e dos hubs; a rota leva à tela-mãe. Nada é apagado.
  "/reports/ai": "/dashboard",
  "/financeiro/orcamento": "/financeiro",
  "/financeiro/planejamento": "/financeiro",
  "/financeiro/dividas": "/financeiro",
  "/emails": "/campaigns",
  "/prospecting": "/crm",
  "/appointments": "/crm",
  "/agentes/factory": "/fluxos",
  "/sistema/live-map": "/sistema",
  "/sistema/design-system": "/sistema",
  "/integracoes/mcp": "/integracoes",
  // Dados públicos viram parte de Integrações (Base de Leads, frente F3).
  "/integracoes/dados-publicos": "/integracoes",
  // Decisão do dono de 26/10 (item 11): Rollout e switchboard sem uso (eva_effect_switchboard vazia).
  "/governanca/rollout": "/empresa",
  // Decisão do dono de 26/10 (item 10): Workflow Studio sem uso (0 workflows). Com o item 14 a
  // Agent Factory também sai, então vai para a visão do Sistema.
  "/agentes/workflows": "/fluxos",
  // Decisões do dono de 26/10 (pedidos 1, 8, 9, 10, 12, 13, 27 e 28): a tela sai do menu, o código
  // fica guardado. Para trazer de volta, tire a linha deste mapa.
  // Pedido da F10 (26/10): o Cockpit foi unificado na Visão geral.
  "/cockpit": "/dashboard",
  // Pedido da F4: Dispositivos, Aquecimento e Plano de chips são uma tela só, Chips.
  "/warmup": "/devices",
  "/devices/plano": "/devices",
  // Pedido da F2: planos moram dentro do produto. A administração da Academy já mora em /produtos/academy (F2); /gestao/academy redireciona para lá em planned-routes.
  "/produtos/mobimedical/planos": "/produtos/mobimedical",
  // Pedido da F12: Manual e Documentação são uma tela só, em abas.
  "/documentacao": "/sistema/manual?aba=documentacao",
  "/documentacao/:slug": "/sistema/manual?aba=documentacao",
  "/agentes/orquestra": "/fluxos",
  "/ajuste-ia": "/sistema",
  "/connect": "/integracoes",
  "/crm/mobimedical-archive": "/crm",
  "/crm/mobimedical-auth-reconcile": "/crm",
  // Rodada final R1: disparos antigos viram Campanhas.
  "/blasts": "/campaigns",
  "/blasts/new": "/campaigns",
};

function normalize(href: string) {
  const path = href.split(/[?#]/, 1)[0] ?? href;
  return path.length > 1 ? path.replace(/\/+$/, "") : path;
}

export function getHiddenWorkspaceRedirect(href: string): string | null {
  return HIDDEN_PLACEHOLDER_WORKSPACES[normalize(href)] ?? null;
}

/** Rotas do App.tsx (fora do V11) que o mapa esconde: o App troca o elemento por Navigate. */
export const HIDDEN_APP_ROUTES = [
  "/reports/ai",
  "/emails",
  "/prospecting",
  "/appointments",
  "/ajuste-ia",
  "/connect",
  "/warmup",
  "/devices/plano",
  "/crm/mobimedical-archive",
  "/crm/mobimedical-auth-reconcile",
  "/blasts",
  "/blasts/new",
] as const;

export function isHiddenWorkspaceHref(href: string): boolean {
  return getHiddenWorkspaceRedirect(href) !== null;
}

/**
 * Telas legadas que saem só do MENU (a rota continua abrindo, nada é apagado) quando a flag
 * `eva.menu_sem_legado` da empresa está ligada. Desligada, o menu é o de hoje.
 */
export const LEGACY_MENU_HIDDEN_HREFS = ["/campaigns", "/crm/lead-vault"] as const;

export function isLegacyMenuHiddenHref(
  href: string,
  context: EvaV11RuntimeContext | null | undefined,
): boolean {
  if (!hasEvaV11Flag(context, "eva.menu_sem_legado")) return false;
  const path = normalize(href);
  return LEGACY_MENU_HIDDEN_HREFS.some(
    (legacy) => path === legacy || path.startsWith(`${legacy}/`),
  );
}
