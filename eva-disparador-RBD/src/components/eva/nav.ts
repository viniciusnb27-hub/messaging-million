import {
  BarChart3,
  Bot,
  BriefcaseBusiness,
  ClipboardList,
  GraduationCap,
  HeartPulse,
  LayoutDashboard,
  MapPinned,
  PackageSearch,
  UtensilsCrossed,
  Users,
  UsersRound,
  Workflow,
  type LucideIcon,
} from "lucide-react";
import type { AppRole } from "@/hooks/useUserRole";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";
import {
  canAccessEvaRoleSurface,
  getEvaRoleSurface,
  getVisibleEvaRoleSurfaces,
  VENDER_SURFACE_ROUTES,
  type EvaWorkContext,
} from "@/lib/eva/role-surface-registry";
import { hasEvaV11Flag, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { FLAG_VENDER_V1 } from "@/lib/eva/vender/contract";

export type EvaNavItem = {
  title: string;
  href: string;
  icon: LucideIcon;
  roles?: AppRole[];
  priority?: number;
  surfaceKey?: string;
};

const executiveRoles: AppRole[] = ["admin", "c_level"];
const peopleLeaders: AppRole[] = [
  "admin",
  "c_level",
  "sales_manager",
  "supervisor",
  "franchise_manager",
];

/**
 * Global navigation contains only EVA OS hubs. Legacy/specialized tools live inside a hub
 * or remain accessible through compatibility routes; they are not competing top-level authorities.
 */
export const evaNavItems: EvaNavItem[] = [
  { title: "Trabalho", href: "/trabalho", icon: ClipboardList, roles: executiveRoles, priority: 2 },
  {
    title: "Clientes",
    href: "/crm/clientes",
    icon: UsersRound,
    roles: ["admin", "c_level", "sales_manager", "supervisor", "seller", "franchise_manager"],
    priority: 3,
  },
  {
    title: "Operação",
    href: "/operacao",
    icon: Workflow,
    roles: ["admin", "c_level", "sales_manager", "supervisor", "franchise_manager", "user"],
    priority: 4,
  },
  { title: "Produtos", href: "/produtos", icon: PackageSearch, roles: executiveRoles, priority: 5 },
  {
    title: "MobiPedidos",
    href: "/mobipedidos",
    icon: UtensilsCrossed,
    roles: executiveRoles,
    priority: 5,
  },
  { title: "Pessoas", href: "/pessoas", icon: Users, roles: peopleLeaders, priority: 6 },
  {
    title: "Financeiro",
    href: "/financeiro",
    icon: BarChart3,
    roles: ["admin", "c_level", "franchise_manager", "seller", "supervisor"],
    priority: 7,
  },
  { title: "Flow e Agentes", href: "/fluxos", icon: Bot, roles: executiveRoles, priority: 8 },
  {
    title: "Meu Dia",
    href: "/crm/meu-dia",
    icon: BriefcaseBusiness,
    roles: ["seller"],
    priority: 1,
  },
  {
    title: "Academy",
    href: "/academy",
    icon: GraduationCap,
    roles: ["seller", "supervisor", "sales_manager", "franchise_manager", "c_level", "admin"],
    priority: 8,
  },
  {
    title: "Minha Unidade",
    href: "/franquia",
    icon: BriefcaseBusiness,
    roles: ["franchise_manager"],
    priority: 1,
  },
  {
    title: "Minha Saúde",
    href: "/cliente/saude",
    icon: HeartPulse,
    roles: ["client"],
    priority: 1,
  },
];

/** Academy nativa (/academy) como botão próprio no menu da Diretoria, depois dos sete espaços. */
const EXECUTIVE_ACADEMY_NAV_ITEM: EvaNavItem = {
  title: "Academy",
  href: "/academy",
  icon: GraduationCap,
  priority: 9,
};

const roleSurfaceIcons: Record<string, LucideIcon> = {
  "seller.day": BriefcaseBusiness,
  "seller.conversations": ClipboardList,
  "seller.customers": UsersRound,
  "seller.sales": BarChart3,
  "seller.academy": GraduationCap,
  "supervisor.home": LayoutDashboard,
  "supervisor.work": ClipboardList,
  "supervisor.team": Users,
  "supervisor.customers": UsersRound,
  "supervisor.sales": BarChart3,
  "supervisor.academy": GraduationCap,
  "supervisor.results": BarChart3,
};

function getRoleSurfaceNavItems(role: AppRole | null, context?: EvaWorkContext | null) {
  if (!role || !context) return [];
  const navigationRole = context === "seller" ? "seller" : "supervisor";
  return getVisibleEvaRoleSurfaces(navigationRole, context).map((surface) => ({
    title: surface.label,
    href: surface.route,
    icon: roleSurfaceIcons[surface.key] ?? BriefcaseBusiness,
    roles: [...surface.roles],
    priority: surface.desktopPriority,
    surfaceKey: surface.key,
  }));
}

/**
 * Modo vendedor (flag eva.vender_v1): Meu Dia, Minhas vendas e Clientes apontam para as rotas
 * novas e o Pipeline sai do menu do vendedor. Com eva.vender_campo também, Campo entra logo
 * depois de Vendas. Flag desligada: devolve os itens como vieram.
 */
const VENDER_SURFACE_LABELS: Record<string, string> = {
  "seller.day": "Hoje",
  "seller.customers": "Carteira",
};

export function aplicarVenderNoMenu<
  T extends { href: string; surfaceKey?: string; title?: string },
>(
  items: T[],
  runtime: EvaV11RuntimeContext | null | undefined,
  context?: EvaWorkContext | null,
): T[] {
  if (context !== "seller" || !hasEvaV11Flag(runtime, FLAG_VENDER_V1)) return items;
  const out = items
    .filter((item) => item.href !== "/crm")
    .map((item) => {
      const route = item.surfaceKey ? VENDER_SURFACE_ROUTES[item.surfaceKey] : undefined;
      if (!route) return item;
      const label = item.surfaceKey ? VENDER_SURFACE_LABELS[item.surfaceKey] : undefined;
      return label ? { ...item, href: route, title: label } : { ...item, href: route };
    });
  const field = getEvaRoleSurface("seller.field");
  const salesIndex = out.findIndex((item) => item.surfaceKey === "seller.sales");
  if (
    !field ||
    salesIndex < 0 ||
    !canAccessEvaRoleSurface(field, runtime) ||
    out.some((item) => item.surfaceKey === field.key)
  ) {
    return out;
  }
  const fieldItem = {
    ...out[salesIndex]!,
    title: field.label,
    href: field.route,
    icon: MapPinned,
    priority: field.desktopPriority,
    surfaceKey: field.key,
  };
  return [...out.slice(0, salesIndex + 1), fieldItem, ...out.slice(salesIndex + 1)];
}

export function getVisibleEvaNavItems(
  role: AppRole | null,
  ownerCLevel = false,
  context?: EvaWorkContext | null,
) {
  if (!role) return [];
  if (ownerCLevel) return [...C_LEVEL_SPACES, EXECUTIVE_ACADEMY_NAV_ITEM];
  if ((role === "seller" || role === "supervisor") && context) {
    return getRoleSurfaceNavItems(role, context);
  }
  return evaNavItems
    .filter((item) => !item.roles || item.roles.includes(role))
    .filter((item) => !isHiddenWorkspaceHref(item.href))
    .sort((a, b) => (a.priority ?? 99) - (b.priority ?? 99));
}

export function getDesktopEvaNavItems(
  role: AppRole | null,
  ownerCLevel = false,
  context?: EvaWorkContext | null,
) {
  return getVisibleEvaNavItems(role, ownerCLevel, context);
}

/** Diretoria: Visão geral e Financeiro sempre entre os 4 primeiros da barra inferior. */
const C_LEVEL_MOBILE_FIRST = ["/dashboard", "/financeiro"];

/**
 * Os 4 atalhos da barra inferior do celular. `items` é o menu já ajustado por perfil e flags
 * (useEvaNavItems); sem ele, usa o menu base do papel.
 */
export function getMobileBottomEvaNavItems<T extends EvaNavItem = EvaNavItem>(
  role: AppRole | null,
  ownerCLevel = false,
  context?: EvaWorkContext | null,
  items?: readonly T[],
): (T | EvaNavItem)[] {
  const base: (T | EvaNavItem)[] = items
    ? [...items]
    : getDesktopEvaNavItems(role, ownerCLevel, context);
  const rank = (item: EvaNavItem) => {
    const index = C_LEVEL_MOBILE_FIRST.indexOf(item.href);
    return index === -1 ? C_LEVEL_MOBILE_FIRST.length : index;
  };
  const ordered = ownerCLevel
    ? base
        .map((item, index) => ({ item, index }))
        .sort((x, y) => rank(x.item) - rank(y.item) || x.index - y.index)
        .map(({ item }) => item)
    : base;
  return withAcademyInMobileBar(ordered);
}

const ACADEMY_HREF = "/academy";

/** Decisão do dono (09/11): o Academy é um dos 4 atalhos fixos do celular para quem tem acesso. */
function withAcademyInMobileBar<T extends EvaNavItem>(items: readonly T[]): T[] {
  const academy = items.find((item) => item.href === ACADEMY_HREF);
  const top = items.slice(0, 4);
  if (!academy || top.includes(academy)) return top;
  return [...items.filter((item) => item !== academy).slice(0, 3), academy];
}

export function getEvaRoleLabel(role: AppRole | null) {
  switch (role) {
    case "admin":
      return "Administrador";
    case "c_level":
      return "Diretoria";
    case "sales_manager":
      return "Gestor comercial";
    case "franchise_manager":
      return "Gestor de franquia";
    case "moderator":
      return "Moderador";
    case "client":
      return "Cliente";
    case "seller":
      return "Vendedor";
    case "supervisor":
      return "Supervisor";
    case "user":
      return "Operador";
    default:
      return "Perfil";
  }
}
