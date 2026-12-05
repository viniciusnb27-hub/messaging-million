import type { AppRole } from "@/hooks/useUserRole";

export type EvaV11ModuleDefinition = {
  key: string;
  path: string;
  title: string;
  group:
    | "Comercial"
    | "Produtos"
    | "Gestão"
    | "Financeiro"
    | "Franquia"
    | "Jurídico"
    | "Administração"
    | "Agentes e Automação";
  capability: string;
  flag: string;
  roles: AppRole[];
};

// Modo vendedor: só vendedor (e supervisor no contexto "Atuar como vendedor"); Diretoria e admin não entram.
const VENDER_ROLES: AppRole[] = ["seller", "supervisor"];

export const EVA_V11_MODULES: EvaV11ModuleDefinition[] = [
  {
    key: "academy",
    path: "/academy",
    title: "Academy",
    group: "Produtos",
    capability: "",
    flag: "",
    // Decisão do dono de 26/10: a Diretoria também vê a trilha do aprendiz.
    roles: ["seller", "supervisor", "sales_manager", "franchise_manager", "c_level", "admin"],
  },
  {
    key: "academy.admin",
    path: "/gestao/academy",
    title: "Gestão Academy",
    group: "Gestão",
    capability: "academy.content.publish",
    flag: "",
    roles: ["c_level"],
  },
  {
    key: "clinic.admin",
    path: "/clinica",
    title: "Clínica",
    group: "Gestão",
    capability: "executive.read",
    flag: "",
    roles: ["c_level"],
  },
  {
    // Registro central cliente × produto × instância (liga/desliga e modo suporte).
    key: "products.instances",
    path: "/produtos/instancias",
    title: "Clientes e instâncias",
    group: "Produtos",
    capability: "executive.read",
    flag: "eva.produtos_instancias",
    roles: ["c_level"],
  },
  {
    key: "mobipedidos.gestao",
    path: "/mobipedidos",
    title: "Gestão MobiPedidos",
    group: "Produtos",
    capability: "executive.read",
    flag: "",
    roles: ["admin", "c_level"],
  },
  {
    key: "seller.home",
    path: "/crm/meu-dia",
    title: "Meu Dia",
    group: "Comercial",
    capability: "sales.workspace.read",
    flag: "eva.seller_workspace",
    roles: ["seller", "supervisor", "sales_manager", "admin", "c_level"],
  },
  // Modo vendedor (Trem V1 "Eva Vende"): tudo atras da flag, que nasce desligada.
  {
    key: "vender.home",
    path: "/vender",
    title: "Hoje",
    group: "Comercial",
    capability: "sales.workspace.read",
    flag: "eva.vender_v1",
    roles: VENDER_ROLES,
  },
  {
    key: "vender.lead",
    path: "/vender/:leadId",
    title: "Atendimento",
    group: "Comercial",
    capability: "sales.workspace.read",
    flag: "eva.vender_v1",
    roles: VENDER_ROLES,
  },
  {
    key: "vender.sales",
    path: "/vender/vendas",
    title: "Vendas",
    group: "Comercial",
    capability: "sales.workspace.read",
    flag: "eva.vender_v1",
    roles: VENDER_ROLES,
  },
  {
    key: "vender.customers",
    path: "/vender/clientes",
    title: "Carteira",
    group: "Comercial",
    capability: "sales.workspace.read",
    flag: "eva.vender_v1",
    roles: VENDER_ROLES,
  },
  {
    key: "vender.field",
    path: "/vender/campo",
    title: "Campo",
    group: "Comercial",
    capability: "sales.workspace.read",
    flag: "eva.vender_campo",
    roles: VENDER_ROLES,
  },
  {
    key: "commercial.conversation_quality",
    path: "/crm/qualidade-conversas",
    title: "Qualidade das conversas",
    group: "Comercial",
    capability: "executive.read",
    flag: "eva.conversation_insights",
    roles: ["admin", "c_level"],
  },
  {
    key: "management.action_history",
    path: "/gestao/historico-acoes",
    title: "Quem fez o quê",
    group: "Gestão",
    capability: "executive.read",
    flag: "eva.diretoria_historico_acoes",
    roles: ["admin", "c_level"],
  },
  {
    key: "management.home",
    path: "/gestao",
    title: "Gestão da empresa",
    group: "Gestão",
    capability: "executive.read",
    flag: "eva.executive_management",
    roles: ["admin", "c_level"],
  },
  {
    key: "management.team",
    path: "/gestao/equipe",
    title: "Equipe",
    group: "Gestão",
    capability: "org.read",
    flag: "eva.team_management",
    roles: ["admin", "c_level", "sales_manager"],
  },
  {
    key: "management.hr",
    path: "/gestao/rh",
    title: "RH",
    group: "Gestão",
    capability: "hr.read",
    flag: "eva.hr",
    roles: ["admin", "c_level"],
  },
  {
    key: "management.goals",
    path: "/gestao/metas",
    title: "Metas",
    group: "Gestão",
    capability: "goals.read",
    flag: "eva.goals",
    roles: ["admin", "c_level", "sales_manager", "supervisor", "franchise_manager"],
  },
  {
    key: "management.revendas",
    path: "/gestao/revendas",
    title: "Revendas",
    group: "Gestão",
    capability: "org.manage",
    flag: "eva.franchise_management",
    roles: ["c_level"],
  },
  {
    key: "management.franchises",
    path: "/gestao/franquias",
    title: "Franquias",
    group: "Gestão",
    capability: "franchise.read.all",
    flag: "eva.franchise_management",
    roles: ["admin", "c_level"],
  },
  {
    key: "management.bi",
    path: "/gestao/bi",
    title: "BI Executivo",
    group: "Gestão",
    capability: "bi.executive.read",
    flag: "eva.executive_bi",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.management",
    path: "/financeiro/gestao",
    title: "Gestão financeira",
    group: "Financeiro",
    capability: "finance.management.read",
    flag: "eva.finance_management",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.people",
    path: "/financeiro/pessoas",
    title: "Pessoas",
    group: "Financeiro",
    capability: "sales.workspace.read",
    flag: "eva.seller_workspace",
    roles: ["seller", "supervisor", "sales_manager", "admin", "c_level"],
  },
  {
    key: "finance.control",
    path: "/financeiro/controle",
    title: "Controle",
    group: "Financeiro",
    capability: "finance.management.read",
    flag: "eva.finance_management",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.dre",
    path: "/financeiro/dre",
    title: "DRE",
    group: "Financeiro",
    capability: "finance.dre.read",
    flag: "eva.finance_dre",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.nfse",
    path: "/financeiro/notas-fiscais",
    title: "Notas fiscais",
    group: "Financeiro",
    capability: "finance.management.read",
    flag: "eva.finance_management",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.centers",
    path: "/financeiro/centros",
    title: "Centros",
    group: "Financeiro",
    capability: "finance.centers.read",
    flag: "eva.finance_centers",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.units",
    path: "/financeiro/unidades",
    title: "Unidades",
    group: "Financeiro",
    capability: "finance.units.read",
    flag: "eva.finance_units",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.debts",
    path: "/financeiro/dividas",
    title: "Dívidas",
    group: "Financeiro",
    capability: "finance.debt.read",
    flag: "eva.finance_debt",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.cash",
    path: "/financeiro/fluxo-caixa",
    title: "Fluxo de Caixa",
    group: "Financeiro",
    capability: "finance.cash.read",
    flag: "eva.finance_cash",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.budget",
    path: "/financeiro/orcamento",
    title: "Orçamento",
    group: "Financeiro",
    capability: "finance.budget.read",
    flag: "eva.finance_budget",
    roles: ["admin", "c_level"],
  },
  {
    key: "finance.planning",
    path: "/financeiro/planejamento",
    title: "Inteligência financeira",
    group: "Financeiro",
    capability: "finance.planning.read",
    flag: "eva.finance_planning",
    roles: ["admin", "c_level"],
  },
  {
    key: "franchise.home",
    path: "/franquia",
    title: "Minha Unidade",
    group: "Franquia",
    capability: "franchise.own.read",
    flag: "eva.franchise_workspace",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    // Painel da unidade para supervisor/vendedor da franquia sem o papel global franchise_manager.
    key: "franchise.unit",
    path: "/franquia/unidade",
    title: "Minha Unidade (painel)",
    group: "Franquia",
    capability: "sales.workspace.read",
    flag: "eva.franquia_equipe",
    roles: ["seller", "supervisor", "franchise_manager", "sales_manager", "admin", "c_level"],
  },
  {
    key: "franchise.leads",
    path: "/franquia/leads",
    title: "Leads da Franquia",
    group: "Franquia",
    capability: "franchise.own.read",
    flag: "eva.franchise_workspace",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "franchise.customers",
    path: "/franquia/clientes",
    title: "Clientes da Franquia",
    group: "Franquia",
    capability: "franchise.own.read",
    flag: "eva.franchise_workspace",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "franchise.team",
    path: "/franquia/equipe",
    title: "Equipe da Franquia",
    group: "Franquia",
    capability: "franchise.own.read",
    flag: "eva.franchise_workspace",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "franchise.sell",
    path: "/franquia/vender",
    title: "Vender",
    group: "Franquia",
    capability: "franchise.own.read",
    flag: "eva.franchise_workspace",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "franchise.commission",
    path: "/franquia/comissao",
    title: "Comissão da Franquia",
    group: "Franquia",
    capability: "franchise.own.read",
    flag: "eva.franchise_workspace",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "franchise.finance",
    path: "/franquia/financeiro",
    title: "Financeiro da Unidade",
    group: "Franquia",
    capability: "franchise.finance.own.read",
    flag: "eva.franchise_finance",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "franchise.bi",
    path: "/franquia/bi",
    title: "BI da Unidade",
    group: "Franquia",
    capability: "franchise.bi.own.read",
    flag: "eva.franchise_bi",
    roles: ["franchise_manager", "admin", "c_level"],
  },
  {
    key: "legal.tenders",
    path: "/juridico/licitacoes",
    title: "Licitações",
    group: "Jurídico",
    capability: "legal.tenders.read",
    flag: "eva.legal_tenders",
    roles: ["admin", "c_level"],
  },
  {
    key: "admin.integrations",
    path: "/admin/integracoes",
    title: "Integrações",
    group: "Administração",
    capability: "integrations.read",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
  },
  {
    key: "integrations.api",
    path: "/admin/integracoes/api",
    title: "Gestor de API",
    group: "Administração",
    capability: "integrations.read",
    flag: "eva.api_manager",
    roles: ["admin", "c_level"],
  },
  {
    key: "automation.orchestra",
    path: "/agentes/orquestra",
    title: "Orquestra",
    group: "Agentes e Automação",
    capability: "orchestration.read",
    flag: "eva.orchestration_center",
    roles: ["admin", "c_level"],
  },
];

export function getEvaV11Module(key: string) {
  return EVA_V11_MODULES.find((module) => module.key === key) ?? null;
}

/**
 * Modules that belong in the application-wide navigation. Domain modules stay
 * inside their CRM, Gestão, Financeiro or Franquia workspace shells so the
 * global sidebar does not become a duplicate sitemap.
 */
const GLOBAL_NAVIGATION_MODULE_KEYS = new Set([
  "management.home",
  "franchise.home",
  "legal.tenders",
  "admin.integrations",
  "automation.orchestra",
]);

export function isGlobalV11NavigationModule(moduleKey: string) {
  return GLOBAL_NAVIGATION_MODULE_KEYS.has(moduleKey);
}
