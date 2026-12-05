import type { AppRole } from "@/hooks/useUserRole";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { FLAG_VENDER_CAMPO, FLAG_VENDER_V1, VENDER_ROUTES } from "@/lib/eva/vender/contract";

export type EvaWorkContext = "seller" | "supervisor";

export function getEvaWorkContextLabel(context: EvaWorkContext) {
  return context === "seller" ? "Vendedora" : "Supervisora";
}

export type EvaRoleSurface = {
  key: string;
  route: string;
  label: string;
  experience: EvaWorkContext;
  requiredCapabilities: readonly string[];
  scope: string;
  featureFlags: readonly string[];
  desktopPriority: number;
  mobilePriority: number;
  readModels: readonly string[];
  commands: readonly string[];
  roles: readonly AppRole[];
};

const SELLER_ROLES: readonly AppRole[] = ["seller"];
const SUPERVISOR_ROLES: readonly AppRole[] = ["supervisor"];

/**
 * Canonical role projection for the first seller/supervisor access slice.
 * Capabilities and RLS remain the authorization authority; this registry only
 * projects the approved experience into navigation, shells and route helpers.
 */
export const EVA_ROLE_SURFACE_REGISTRY: readonly EvaRoleSurface[] = [
  {
    key: "seller.day",
    route: "/crm/meu-dia",
    label: "Meu Dia",
    experience: "seller",
    requiredCapabilities: ["sales.workspace.read"],
    scope: "self_or_assigned_portfolio",
    featureFlags: ["eva.seller_workspace"],
    desktopPriority: 1,
    mobilePriority: 1,
    readModels: ["eva_seller_workspace_summary", "eva_seller_action_queue"],
    commands: ["eva_seller_set_next_action", "eva_seller_set_stage"],
    roles: SELLER_ROLES,
  },
  {
    key: "seller.conversations",
    route: "/inbox",
    label: "Conversas",
    experience: "seller",
    // /inbox is still protected by the existing authenticated role boundary;
    // no inbox capability is materialized in the current runtime contract.
    requiredCapabilities: [],
    scope: "assigned_eligible",
    featureFlags: [],
    desktopPriority: 2,
    mobilePriority: 2,
    readModels: ["conversations", "messages", "eva_customer_360_current_moment"],
    commands: ["send-message", "eva_command_submit"],
    roles: SELLER_ROLES,
  },
  {
    key: "seller.customers",
    route: "/crm/clientes",
    label: "Clientes",
    experience: "seller",
    requiredCapabilities: ["sales.workspace.read"],
    scope: "portfolio",
    featureFlags: [],
    desktopPriority: 3,
    mobilePriority: 3,
    readModels: ["eva_customer_360", "eva_customer_360_current_moment"],
    commands: ["eva_seller_set_next_action"],
    roles: SELLER_ROLES,
  },
  {
    key: "seller.sales",
    route: "/crm/vendas",
    label: "Minhas vendas",
    experience: "seller",
    requiredCapabilities: ["sales.workspace.read"],
    scope: "portfolio",
    featureFlags: [],
    desktopPriority: 4,
    mobilePriority: 4,
    readModels: ["eva_seller_my_proposals", "eva_seller_workspace_summary"],
    commands: ["eva_seller_proposal_save", "eva_seller_proposal_cancel"],
    roles: SELLER_ROLES,
  },
  {
    // Só existe no modo vendedor: entra no menu pelo aplicarVenderNoMenu, com as duas flags.
    key: "seller.field",
    route: VENDER_ROUTES.field,
    label: "Campo",
    experience: "seller",
    // Mesma capacidade do módulo vender.field.
    requiredCapabilities: ["sales.workspace.read"],
    scope: "portfolio",
    featureFlags: [FLAG_VENDER_V1, FLAG_VENDER_CAMPO],
    desktopPriority: 5,
    mobilePriority: 5,
    readModels: ["eva_seller_action_queue", "eva_field_seller_code"],
    commands: ["eva_seller_set_next_action"],
    roles: SELLER_ROLES,
  },
  {
    key: "seller.academy",
    route: "/academy",
    label: "Academy",
    experience: "seller",
    requiredCapabilities: [],
    scope: "self",
    featureFlags: [],
    desktopPriority: 6,
    mobilePriority: 6,
    readModels: ["eva_academy_snapshot"],
    commands: ["eva_academy_enroll", "eva_academy_complete_lesson"],
    roles: SELLER_ROLES,
  },
  {
    key: "supervisor.home",
    route: "/supervisao",
    label: "Supervisão",
    experience: "supervisor",
    requiredCapabilities: ["supervision.workspace.read"],
    scope: "authorized_team",
    featureFlags: [],
    desktopPriority: 1,
    mobilePriority: 1,
    readModels: ["eva_supervisor_commercial_summary"],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
  {
    key: "supervisor.work",
    route: "/supervisao/trabalho",
    label: "Trabalho",
    experience: "supervisor",
    requiredCapabilities: ["supervision.workspace.read"],
    scope: "authorized_team",
    featureFlags: [],
    desktopPriority: 2,
    mobilePriority: 2,
    readModels: ["eva_supervisor_commercial_summary"],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
  {
    key: "supervisor.team",
    route: "/supervisao/equipe",
    label: "Equipe",
    experience: "supervisor",
    requiredCapabilities: ["supervision.team.read"],
    scope: "authorized_team",
    featureFlags: [],
    desktopPriority: 3,
    mobilePriority: 3,
    readModels: ["eva_supervisor_commercial_summary"],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
  {
    key: "supervisor.customers",
    route: "/supervisao/clientes",
    label: "Clientes",
    experience: "supervisor",
    requiredCapabilities: ["supervision.team.read"],
    scope: "authorized_team",
    featureFlags: [],
    desktopPriority: 4,
    mobilePriority: 4,
    readModels: ["eva_supervisor_customer_list"],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
  {
    key: "supervisor.sales",
    route: "/supervisao/vendas",
    label: "Vendas",
    experience: "supervisor",
    requiredCapabilities: ["supervision.team.read"],
    scope: "authorized_team",
    featureFlags: [],
    desktopPriority: 5,
    mobilePriority: 5,
    readModels: ["eva_supervisor_commercial_summary"],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
  {
    key: "supervisor.academy",
    route: "/academy",
    label: "Academy",
    experience: "supervisor",
    requiredCapabilities: [],
    scope: "authorized_team",
    featureFlags: [],
    desktopPriority: 6,
    mobilePriority: 6,
    readModels: [],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
  {
    key: "supervisor.results",
    route: "/supervisao/resultados",
    label: "Resultados",
    experience: "supervisor",
    requiredCapabilities: ["supervision.results.read"],
    scope: "authorized_team+self_compensation",
    featureFlags: [],
    desktopPriority: 7,
    mobilePriority: 7,
    readModels: ["eva_supervisor_commercial_summary"],
    commands: [],
    roles: SUPERVISOR_ROLES,
  },
] as const;

/**
 * Com a flag eva.vender_v1 ligada, estas superficies do vendedor passam a abrir as telas do modo
 * vendedor. Flag desligada: nada muda (a rota do registro continua a de sempre).
 */
export const VENDER_SURFACE_ROUTES: Readonly<Record<string, string>> = {
  "seller.day": VENDER_ROUTES.home,
  "seller.sales": VENDER_ROUTES.sales,
  "seller.customers": VENDER_ROUTES.customers,
  "seller.field": VENDER_ROUTES.field,
};

/** Superfícies que só existem no modo vendedor: ficam fora do menu base e entram com as flags. */
export function isVenderOnlyEvaRoleSurface(surface: Pick<EvaRoleSurface, "featureFlags">) {
  return surface.featureFlags.includes(FLAG_VENDER_V1);
}

export function resolveEvaRoleSurfaceRoute(
  surface: Pick<EvaRoleSurface, "key" | "route">,
  runtime: EvaV11RuntimeContext | null | undefined,
) {
  const venderRoute = VENDER_SURFACE_ROUTES[surface.key];
  return venderRoute && hasEvaV11Flag(runtime, FLAG_VENDER_V1) ? venderRoute : surface.route;
}

export function getEvaRoleSurface(key: string) {
  return EVA_ROLE_SURFACE_REGISTRY.find((surface) => surface.key === key) ?? null;
}

export function getEvaRoleSurfaceForPath(pathname: string, context?: EvaWorkContext | null) {
  // Rotas do modo vendedor: a mais especifica vence (/vender/vendas antes de /vender/:leadId).
  if (pathname === VENDER_ROUTES.home || pathname.startsWith(`${VENDER_ROUTES.home}/`)) {
    const key =
      Object.entries(VENDER_SURFACE_ROUTES)
        .filter(([, route]) => pathname === route || pathname.startsWith(`${route}/`))
        .sort((a, b) => b[1].length - a[1].length)[0]?.[0] ?? "seller.day";
    const surface = getEvaRoleSurface(key);
    if (surface && (!context || surface.experience === context)) return surface;
  }
  return (
    EVA_ROLE_SURFACE_REGISTRY.find(
      (surface) =>
        (!context || surface.experience === context) &&
        (pathname === surface.route || pathname.startsWith(`${surface.route}/`)),
    ) ?? null
  );
}

export function getAvailableEvaWorkContexts(
  roles: readonly AppRole[] | undefined,
  role: AppRole | null,
): EvaWorkContext[] {
  const knownRoles = new Set<AppRole>([...(roles ?? []), ...(role ? [role] : [])]);
  return (["seller" as const, "supervisor" as const] as const).filter((context) =>
    [...knownRoles].some((knownRole) =>
      EVA_ROLE_SURFACE_REGISTRY.some(
        (surface) => surface.experience === context && surface.roles.includes(knownRole),
      ),
    ),
  );
}

export function getDefaultEvaWorkContext(
  roles: readonly AppRole[] | undefined,
  role: AppRole | null,
  stored?: string | null,
): EvaWorkContext | null {
  const available = getAvailableEvaWorkContexts(roles, role);
  if (stored && available.includes(stored as EvaWorkContext)) return stored as EvaWorkContext;
  if (role === "seller" && available.includes("seller")) return "seller";
  if (role === "supervisor" && available.includes("supervisor")) return "supervisor";
  return available[0] ?? null;
}

export function evaWorkContextStorageKey(userId?: string | null) {
  return userId ? `eva.active-work-context.${userId}` : null;
}

export function getStoredEvaWorkContext(userId?: string | null) {
  const key = evaWorkContextStorageKey(userId);
  if (!key || typeof window === "undefined") return null;
  try {
    return window.localStorage.getItem(key);
  } catch {
    return null;
  }
}

export function setStoredEvaWorkContext(
  userId: string | null | undefined,
  context: EvaWorkContext,
) {
  const key = evaWorkContextStorageKey(userId);
  if (!key || typeof window === "undefined") return;
  try {
    window.localStorage.setItem(key, context);
  } catch {
    // A storage failure must not change authorization or interrupt navigation.
  }
}

export function getEvaRoleSurfaceHome(
  roles: readonly AppRole[] | undefined,
  role: AppRole | null,
  context?: EvaWorkContext | null,
) {
  const activeContext = context ?? getDefaultEvaWorkContext(roles, role);
  return (
    EVA_ROLE_SURFACE_REGISTRY.find(
      (surface) => surface.experience === activeContext && surface.desktopPriority === 1,
    )?.route ?? "/crm"
  );
}

export function canAccessEvaRoleSurface(
  surface: EvaRoleSurface | null | undefined,
  runtime: EvaV11RuntimeContext | null | undefined,
) {
  if (!surface || !runtime) return false;
  return (
    surface.requiredCapabilities.every((capability) => hasEvaV11Capability(runtime, capability)) &&
    surface.featureFlags.every((flag) => hasEvaV11Flag(runtime, flag))
  );
}

export function getVisibleEvaRoleSurfaces(
  role: AppRole | null,
  context: EvaWorkContext | null | undefined,
) {
  if (!role || !context) return [];
  return EVA_ROLE_SURFACE_REGISTRY.filter(
    (surface) =>
      surface.experience === context &&
      surface.roles.includes(role) &&
      !isVenderOnlyEvaRoleSurface(surface),
  ).sort((left, right) => left.desktopPriority - right.desktopPriority);
}
