import {
  Activity,
  BadgeDollarSign,
  BellRing,
  Blocks,
  BriefcaseBusiness,
  Building2,
  CarFront,
  CarTaxiFront,
  FileClock,
  FileSignature,
  FileSpreadsheet,
  Files,
  HandCoins,
  HeartPulse,
  KeyRound,
  Landmark,
  LayoutDashboard,
  Package,
  PlugZap,
  ReceiptText,
  Scale,
  Settings,
  Users,
  Warehouse,
  Workflow,
  Wrench,
} from "lucide-react";
import type { PlatformModule } from "@yatta/tenant-config";

export interface NavItem {
  to: string;
  label: string;
  icon: typeof LayoutDashboard;
  /** Módulo base que precisa estar ligado para o item aparecer. */
  module: PlatformModule;
  /** Todos estes módulos também precisam estar ligados. */
  requiredModules?: readonly PlatformModule[];
  /** Pelo menos um destes módulos precisa estar ligado. */
  anyModules?: readonly PlatformModule[];
  /**
   * Só aparece quando o módulo foi contratado (está em `tenant.modules`), e
   * não quando entra apenas como dependência técnica de outro módulo.
   */
  contractedOnly?: boolean;
  /** Só aparece para quem administra a empresa (admin.full). */
  adminOnly?: boolean;
}

export interface NavGroup {
  label: string;
  items: NavItem[];
  /** Grupo sempre aberto, sem botão de recolher. */
  pinned?: boolean;
  /** Grupo começa aberto (o usuário ainda pode recolher). */
  defaultOpen?: boolean;
}

export interface NavigationContext {
  hasModule: (module: PlatformModule) => boolean;
  /** Tenant comercial EVA Flow (catálogo de módulos de parceiros). */
  isFlow: boolean;
  /**
   * Módulo listado em `tenant.modules` (contratado). Sem esta função, vale
   * `hasModule`.
   */
  isContracted?: (module: PlatformModule) => boolean;
  /** Usuário pode gerenciar os acessos da equipe (admin.full). Padrão: não. */
  canManageStaff?: boolean;
}

const VEHICLE_MODULES: readonly PlatformModule[] = ["vehicle_sales", "vehicle_rentals"];
/** Empresa de planos (Cruzeiro do Sul): a rota /comissoes só abre para ela. */
const PLAN_MODULES: readonly PlatformModule[] = ["funeral_assistance", "telemedicine"];

/** Acessos da equipe: neutro (vale para qualquer cliente), só para administradores. */
const staffAccessItem: NavItem = {
  to: "/acessos",
  label: "Acessos da equipe",
  icon: KeyRound,
  module: "settings",
  adminOnly: true,
};

/** Navegação padrão (planos, benefícios, Flow genérico e imóveis). */
const defaultNavGroups: NavGroup[] = [
  {
    label: "Operação",
    pinned: true,
    items: [
      { to: "/", label: "Início", icon: LayoutDashboard, module: "dashboard" },
      { to: "/clientes", label: "Clientes", icon: Users, module: "customers" },
      { to: "/equipe", label: "Equipe comercial", icon: Users, module: "sales" },
      { to: "/contratos", label: "Contratos", icon: FileSignature, module: "contracts" },
      {
        to: "/contratos-software",
        label: "Contratos de software",
        icon: FileSignature,
        module: "software_contracts",
      },
      { to: "/recebiveis", label: "Recebíveis", icon: FileClock, module: "receivable_schedules" },
      { to: "/telemedicina", label: "Telemedicina", icon: HeartPulse, module: "telemedicine" },
      { to: "/assistencia", label: "Assistência", icon: Activity, module: "funeral_assistance" },
    ],
  },
  {
    label: "Jurídico",
    defaultOpen: true,
    items: [
      {
        to: "/juridico/clientes",
        label: "Clientes e casos",
        icon: Scale,
        module: "juridico.clientes",
      },
      {
        to: "/juridico/honorarios",
        label: "Honorários",
        icon: HandCoins,
        module: "juridico.honorarios",
      },
    ],
  },
  {
    label: "Gestão",
    items: [
      {
        to: "/produtos",
        label: "Produtos",
        icon: Package,
        module: "catalog",
        contractedOnly: true,
      },
      { to: "/vendas", label: "Vendas", icon: BriefcaseBusiness, module: "sales" },
      { to: "/financeiro", label: "Financeiro", icon: ReceiptText, module: "billing" },
      {
        to: "/comissoes",
        label: "Comissões",
        icon: BadgeDollarSign,
        module: "commissions",
        anyModules: PLAN_MODULES,
      },
      { to: "/configuracoes", label: "Configurações", icon: Settings, module: "settings" },
      staffAccessItem,
      {
        to: "/workflows",
        label: "Fluxos de trabalho",
        icon: Workflow,
        module: "workflow_engine",
      },
      { to: "/notificacoes", label: "Notificações", icon: BellRing, module: "notifications" },
      { to: "/modelos-documentos", label: "Documentos", icon: Files, module: "document_builder" },
      { to: "/importacoes", label: "Importações", icon: FileSpreadsheet, module: "imports" },
      { to: "/integracoes", label: "Integrações", icon: PlugZap, module: "integrations" },
    ],
  },
  {
    label: "Patrimônio",
    items: [
      { to: "/patrimonio", label: "Patrimônio", icon: Landmark, module: "assets" },
      {
        to: "/vendas-veiculos",
        label: "Venda de veículos",
        icon: CarFront,
        module: "vehicle_sales",
      },
      {
        to: "/locacoes-imoveis",
        label: "Gestão de Imóveis",
        icon: Building2,
        module: "property_leases",
      },
      {
        to: "/locacoes-veiculos",
        label: "Locação de veículos",
        icon: CarTaxiFront,
        module: "vehicle_rentals",
      },
      {
        to: "/despesas-ativos",
        label: "Despesas dos ativos",
        icon: Wrench,
        module: "asset_expenses",
      },
      {
        to: "/fabrica-produto",
        label: "Fábrica do produto",
        icon: Blocks,
        module: "custom_fields",
      },
    ],
  },
];

/**
 * Navegação para tenants com módulos de veículos (ex.: Celomar).
 * As rotas /estoque e /cobrancas/operacoes são entregues por outras frentes;
 * as entradas ficam condicionadas aos módulos do tenant.
 */
const vehicleNavGroups: NavGroup[] = [
  {
    label: "Início",
    pinned: true,
    items: [{ to: "/", label: "Início", icon: LayoutDashboard, module: "dashboard" }],
  },
  {
    label: "Veículos",
    defaultOpen: true,
    items: [
      {
        to: "/estoque",
        label: "Estoque",
        icon: Warehouse,
        module: "assets",
        anyModules: VEHICLE_MODULES,
      },
      { to: "/vendas-veiculos", label: "Vendas", icon: CarFront, module: "vehicle_sales" },
      {
        to: "/locacoes-veiculos",
        label: "Locações",
        icon: CarTaxiFront,
        module: "vehicle_rentals",
      },
      { to: "/despesas-ativos", label: "Despesas", icon: Wrench, module: "asset_expenses" },
    ],
  },
  {
    label: "Financeiro",
    defaultOpen: true,
    items: [
      { to: "/recebiveis", label: "Recebíveis", icon: FileClock, module: "receivable_schedules" },
      {
        to: "/cobrancas/operacoes",
        label: "Operações de cobrança",
        icon: HandCoins,
        module: "billing",
        requiredModules: ["receivable_schedules"],
      },
      { to: "/financeiro", label: "Financeiro", icon: ReceiptText, module: "billing" },
    ],
  },
  {
    label: "Clientes",
    defaultOpen: true,
    items: [{ to: "/clientes", label: "Clientes e empresas", icon: Users, module: "customers" }],
  },
  {
    label: "Contratos",
    defaultOpen: true,
    items: [
      { to: "/contratos", label: "Contratos", icon: FileSignature, module: "contracts" },
      {
        to: "/modelos-documentos",
        label: "Modelos de documentos",
        icon: Files,
        module: "document_builder",
      },
    ],
  },
  {
    label: "Configurações",
    defaultOpen: true,
    items: [
      { to: "/configuracoes", label: "Configurações", icon: Settings, module: "settings" },
      staffAccessItem,
      { to: "/integracoes", label: "Integrações", icon: PlugZap, module: "integrations" },
      {
        to: "/notificacoes",
        label: "Régua de cobrança",
        icon: BellRing,
        module: "notifications",
      },
      { to: "/importacoes", label: "Importações", icon: FileSpreadsheet, module: "imports" },
    ],
  },
];

/** Rotas que o layout de veículos não mostra: o estoque substitui patrimônio e produtos. */
const vehicleReplacedRoutes = new Set(["/patrimonio", "/produtos"]);

export function hasVehicleModules(hasModule: NavigationContext["hasModule"]): boolean {
  return VEHICLE_MODULES.some((module) => hasModule(module));
}

function isItemVisible(
  item: NavItem,
  {
    hasModule,
    isContracted = hasModule,
    canManageStaff = false,
  }: Pick<NavigationContext, "hasModule" | "isContracted" | "canManageStaff">,
): boolean {
  return (
    hasModule(item.module) &&
    (!item.adminOnly || canManageStaff) &&
    (!item.contractedOnly || isContracted(item.module)) &&
    (item.requiredModules ?? []).every((module) => hasModule(module)) &&
    (!item.anyModules || item.anyModules.some((module) => hasModule(module)))
  );
}

function filterGroups(
  groups: NavGroup[],
  context: Pick<NavigationContext, "hasModule" | "isContracted" | "canManageStaff">,
): NavGroup[] {
  return groups
    .map((group) => ({
      ...group,
      items: group.items.filter((item) => isItemVisible(item, context)),
    }))
    .filter((group) => group.items.length > 0);
}

function buildDefaultNavigation(context: NavigationContext): NavGroup[] {
  const { hasModule, isFlow } = context;
  const assetVertical = hasModule("assets");
  const propertyOnlyAssets = hasModule("property_leases") && !hasVehicleModules(hasModule);
  const groups = defaultNavGroups.map((group) => ({
    ...group,
    label: propertyOnlyAssets && group.label === "Patrimônio" ? "Gestão de Imóveis" : group.label,
    items: group.items.map((item): NavItem => {
      if (item.to === "/clientes") {
        return { ...item, label: isFlow || assetVertical ? "Clientes e empresas" : "Clientes" };
      }
      if (isFlow && item.to === "/assistencia") {
        return { ...item, label: "Módulos da EVA Flow", module: "catalog" };
      }
      if (propertyOnlyAssets && item.to === "/patrimonio") return { ...item, label: "Imóveis" };
      if (propertyOnlyAssets && item.to === "/locacoes-imoveis") {
        return { ...item, label: "Locações" };
      }
      return item;
    }),
  }));
  return filterGroups(groups, context);
}

function buildVehicleNavigation(context: NavigationContext): NavGroup[] {
  const groups = filterGroups(vehicleNavGroups, context);
  const covered = new Set(groups.flatMap((group) => group.items.map((item) => item.to)));
  // Módulos ligados que não têm lugar no layout de veículos continuam acessíveis.
  const leftovers = buildDefaultNavigation(context)
    .flatMap((group) => group.items)
    .filter((item) => !covered.has(item.to) && !vehicleReplacedRoutes.has(item.to))
    .map((item) => (item.to === "/vendas" ? { ...item, label: "Vendas de produtos" } : item));
  if (leftovers.length > 0) {
    const settingsIndex = groups.findIndex((group) => group.label === "Configurações");
    const others: NavGroup = { label: "Outros módulos", items: leftovers };
    if (settingsIndex >= 0) groups.splice(settingsIndex, 0, others);
    else groups.push(others);
  }
  return groups;
}

/** Monta o menu lateral conforme os módulos do tenant. */
export function buildNavigation(context: NavigationContext): NavGroup[] {
  return hasVehicleModules(context.hasModule)
    ? buildVehicleNavigation(context)
    : buildDefaultNavigation(context);
}

/** Diz se a rota atual pertence ao item (inclui sub-rotas, exceto para "/"). */
export function isNavItemActive(item: Pick<NavItem, "to">, pathname: string): boolean {
  if (item.to === "/") return pathname === "/";
  return pathname === item.to || pathname.startsWith(`${item.to}/`);
}

// ---------------------------------------------------------------------------
// Título do topo (AppShell) e da aba
// ---------------------------------------------------------------------------

const routeTitles: Record<string, string> = {
  "/": "Visão geral",
  "/clientes": "Clientes",
  "/clientes/novo": "Novo cliente",
  "/vendas": "Vendas",
  "/equipe": "Gestão de vendedores",
  "/acessos": "Acessos da equipe",
  "/produtos": "Produtos e ofertas",
  "/contratos": "Contratos",
  "/financeiro": "Financeiro",
  "/comissoes": "Comissões",
  "/telemedicina": "Telemedicina",
  "/assistencia": "Assistência funerária",
  "/assistencia-funeraria": "Planos funerários",
  "/contratos-software": "Contratos de software",
  "/juridico/clientes": "Clientes e casos",
  "/juridico/honorarios": "Honorários",
  "/patrimonio": "Patrimônio",
  "/estoque": "Estoque de veículos",
  "/vendas-veiculos": "Venda de veículos",
  "/locacoes-imoveis": "Gestão de Imóveis",
  "/locacoes-veiculos": "Locação de veículos",
  "/despesas-ativos": "Despesas dos ativos",
  "/recebiveis": "Recebíveis",
  "/cobrancas/operacoes": "Operações de cobrança",
  "/operacoes/nova": "Nova operação",
  "/workflows": "Fluxos de trabalho",
  "/notificacoes": "Notificações",
  "/modelos-documentos": "Modelos de documentos",
  "/importacoes": "Importações",
  "/fabrica-produto": "Fábrica do produto",
  "/integracoes": "Integrações",
  "/configuracoes": "Configurações",
  "/configuracoes/regras-do-plano": "Regras do plano",
  "/configuracoes/assistencia": "Etapas da assistência funeral",
  "/yatta": "Clientes da plataforma",
  "/yatta/suporte": "Console de suporte",
  "/yatta/fabrica": "Fábrica de tenants",
  "/yatta/faturamento": "Faturamento SaaS",
};

/** Títulos próprios do layout de veículos (ex.: Celomar). */
const vehicleTitles: Record<string, string> = {
  "/clientes": "Clientes e empresas",
  "/vendas-veiculos": "Vendas de veículos",
  "/locacoes-veiculos": "Locações de veículos",
  "/despesas-ativos": "Despesas dos veículos",
  "/notificacoes": "Régua de cobrança",
};

/**
 * Títulos de /operacoes/nova por tipo (?tipo=). Diferem do título do formulário
 * (ex.: "Nova venda de veículo") para não repetir o mesmo cabeçalho na tela.
 */
const operationTitles: Record<string, string> = {
  counterparty: "Nova operação · Cliente ou empresa",
  vehicle: "Nova operação · Cadastro de veículo",
  property: "Nova operação · Cadastro de imóvel",
  "vehicle-sale": "Nova operação · Venda de veículo",
  "property-lease": "Nova operação · Locação de imóvel",
  "vehicle-rental": "Nova operação · Locação de veículo",
  expense: "Nova operação · Despesa de ativo",
};

export interface PageTitleContext {
  pathname: string;
  /** Query string da rota (com ou sem "?"). */
  search?: string;
  hasModule: NavigationContext["hasModule"];
  isFlow: boolean;
  /** Usado só quando nenhuma rota conhecida casa com o caminho. */
  fallback: string;
}

function normalizePath(pathname: string): string {
  const trimmed = pathname.replace(/\/+$/, "");
  return trimmed === "" ? "/" : trimmed;
}

/**
 * Título da página atual. Cobre as rotas do menu, as rotas novas (/estoque,
 * /cobrancas/operacoes, /operacoes/nova e seus tipos) e sub-rotas, que herdam
 * o título da rota-mãe conhecida mais próxima antes de cair no nome do parceiro.
 */
export function resolvePageTitle({
  pathname,
  search = "",
  hasModule,
  isFlow,
  fallback,
}: PageTitleContext): string {
  const path = normalizePath(pathname);
  const vehicleLayout = hasVehicleModules(hasModule);
  const propertyOnlyAssets = hasModule("property_leases") && !vehicleLayout;

  if (isFlow && path === "/assistencia") return "Módulos da EVA Flow";
  if (propertyOnlyAssets && path === "/patrimonio") return "Imóveis";
  if (path === "/operacoes/nova") {
    const type = new URLSearchParams(search).get("tipo") ?? "counterparty";
    return operationTitles[type] ?? routeTitles[path] ?? fallback;
  }
  const exact = (vehicleLayout ? vehicleTitles[path] : undefined) ?? routeTitles[path];
  if (exact) return exact;
  if (path.startsWith("/clientes/")) {
    return hasModule("assets") || isFlow ? "Detalhes do cliente" : "Detalhes da família";
  }
  // Sub-rota sem título próprio: usa a rota-mãe conhecida mais próxima.
  const segments = path.split("/").filter(Boolean);
  for (let size = segments.length - 1; size > 0; size -= 1) {
    const parent = `/${segments.slice(0, size).join("/")}`;
    const title = (vehicleLayout ? vehicleTitles[parent] : undefined) ?? routeTitles[parent];
    if (title) return title;
  }
  return fallback;
}
