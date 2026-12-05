import type { ReactNode } from "react";
import type { LucideIcon } from "lucide-react";
import { Link, Navigate, useLocation } from "react-router-dom";
import type { AppRole } from "@/hooks/useUserRole";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { isHiddenWorkspaceHref, isLegacyMenuHiddenHref } from "@/lib/eva/v11/hidden-workspaces";
import { getEvaV11Module } from "@/lib/eva/v11/modules";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import {
  canAccessEvaRoleSurface,
  getDefaultEvaWorkContext,
  getEvaRoleSurface,
  getEvaRoleSurfaceForPath,
  getEvaRoleSurfaceHome,
  getStoredEvaWorkContext,
  type EvaWorkContext,
} from "@/lib/eva/role-surface-registry";
import { cn } from "@/lib/utils";

export type DomainNavigationItem = {
  label: string;
  href: string;
  icon: LucideIcon;
  group?: string;
  moduleKey?: string;
  surfaceKey?: string;
  /**
   * A workspace can project a more restrictive acting context than the user's
   * aggregate roles. This keeps a dual-role operator in the seller experience
   * from discovering supervisor/growth destinations by accident.
   */
  hiddenInContexts?: readonly EvaWorkContext[];
};

function canAccessItem(
  context: ReturnType<typeof useEvaV11Runtime>["data"],
  item: DomainNavigationItem,
  activeContext?: EvaWorkContext | null,
) {
  if (activeContext && item.hiddenInContexts?.includes(activeContext)) return false;
  if (item.surfaceKey) {
    const surface = getEvaRoleSurface(item.surfaceKey);
    if (surface && activeContext && surface.experience !== activeContext) return false;
    if (surface && context) return canAccessEvaRoleSurface(surface, context);
  }
  if (!item.moduleKey) return true;
  const module = getEvaV11Module(item.moduleKey);
  if (!module) return false;
  // Mirror V11ModuleRouteGuard exactly, so a visible item never bounces back.
  const hasAllowedRole = module.roles.some((role) =>
    (context?.roles as string[] | undefined)?.includes(role),
  );
  return (
    hasAllowedRole &&
    (module.flag ? hasEvaV11Flag(context, module.flag) : true) &&
    hasEvaV11Capability(context, module.capability)
  );
}

function matchesPath(href: string, pathname: string) {
  return pathname === href || pathname.startsWith(`${href}/`);
}

export function getCurrentDomainHref(items: readonly DomainNavigationItem[], pathname: string) {
  return items
    .filter((item) => matchesPath(item.href, pathname))
    .sort((left, right) => right.href.length - left.href.length)[0]?.href;
}

export function DomainWorkspaceShell({
  label,
  items,
  activeContext,
  children,
}: {
  label: string;
  items: readonly DomainNavigationItem[];
  activeContext?: EvaWorkContext | null;
  children: ReactNode;
}) {
  const runtime = useEvaV11Runtime();
  const location = useLocation();
  const runtimeRoles = (runtime.data?.roles ?? []) as AppRole[];
  const runtimeRole = runtimeRoles.includes("supervisor")
    ? "supervisor"
    : runtimeRoles.includes("seller")
      ? "seller"
      : null;
  const resolvedContext =
    activeContext ??
    getDefaultEvaWorkContext(
      runtimeRoles,
      runtimeRole,
      getStoredEvaWorkContext(runtime.data?.userId),
    );
  const requestedSurface = getEvaRoleSurfaceForPath(location.pathname, resolvedContext);

  if (requestedSurface && runtime.isLoading) return <div aria-busy="true" />;
  if (requestedSurface && !canAccessEvaRoleSurface(requestedSurface, runtime.data)) {
    return (
      <Navigate to={getEvaRoleSurfaceHome(runtimeRoles, runtimeRole, resolvedContext)} replace />
    );
  }

  const visibleItems = items.filter(
    (item) =>
      !isHiddenWorkspaceHref(item.href) &&
      !isLegacyMenuHiddenHref(item.href, runtime.data) &&
      canAccessItem(runtime.data, item, resolvedContext),
  );
  const requestedItem = items
    .filter((item) => matchesPath(item.href, location.pathname))
    .sort((left, right) => right.href.length - left.href.length)[0];
  // Item com módulo ou superfície depende do runtime: sem esperar, o link direto pula para a home.
  if (requestedItem && (requestedItem.moduleKey || requestedItem.surfaceKey) && runtime.isLoading)
    return <div aria-busy="true" />;
  if (requestedItem && !canAccessItem(runtime.data, requestedItem, resolvedContext)) {
    return (
      <Navigate to={getEvaRoleSurfaceHome(runtimeRoles, runtimeRole, resolvedContext)} replace />
    );
  }
  const currentHref = getCurrentDomainHref(visibleItems, location.pathname);
  const navigationGroups = visibleItems.reduce<
    Array<{ label?: string; items: DomainNavigationItem[] }>
  >((groups, item) => {
    const current = groups.at(-1);
    if (!current || current.label !== item.group) groups.push({ label: item.group, items: [item] });
    else current.items.push(item);
    return groups;
  }, []);

  return (
    <div className="space-y-4 lg:space-y-0">
      <nav
        aria-label={label}
        className="-mx-4 overflow-x-auto px-4 py-1 sm:-mx-6 sm:px-6 lg:hidden"
      >
        <div className="flex min-w-max items-center gap-1">
          {visibleItems.map((item) => (
            <DomainNavLink
              key={item.href}
              item={item}
              current={item.href === currentHref}
              compact
            />
          ))}
        </div>
      </nav>

      <div className="lg:grid lg:grid-cols-[14.5rem_minmax(0,1fr)] lg:gap-7">
        <aside className="hidden lg:block">
          <nav
            aria-label={label}
            className="sticky top-[calc(78px+1rem)] space-y-1 rounded-[1.35rem] border border-eva-v-border bg-card/80 p-3"
          >
            <p className="px-3 pb-2 pt-2 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
              {label}
            </p>
            {navigationGroups.map((group, index) => (
              <div
                key={group.label ?? `navigation-${index}`}
                className={index ? "pt-3" : undefined}
              >
                {group.label ? (
                  <p className="px-3 pb-1 text-xs uppercase tracking-wide text-muted-foreground">
                    {group.label}
                  </p>
                ) : null}
                {group.items.map((item) => (
                  <DomainNavLink key={item.href} item={item} current={item.href === currentHref} />
                ))}
              </div>
            ))}
          </nav>
        </aside>
        <div className="min-w-0">{children}</div>
      </div>
    </div>
  );
}

function DomainNavLink({
  item,
  current,
  compact = false,
}: {
  item: DomainNavigationItem;
  current: boolean;
  compact?: boolean;
}) {
  const Icon = item.icon;
  return (
    <Link
      to={item.href}
      aria-current={current ? "page" : undefined}
      className={cn(
        "relative flex items-center gap-2 text-sm font-medium transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
        compact
          ? "min-h-11 whitespace-nowrap rounded-full px-4 text-muted-foreground hover:bg-foreground/[0.04] hover:text-foreground"
          : "min-h-11 rounded-[0.9rem] px-3 text-muted-foreground hover:bg-foreground/[0.04] hover:text-foreground",
        current && "bg-eva-v-action-soft font-semibold text-foreground",
      )}
    >
      {current && !compact ? (
        <span
          aria-hidden="true"
          className="absolute inset-y-2 left-0 w-[3px] rounded-full bg-primary"
        />
      ) : null}
      <Icon className="size-[18px] shrink-0" aria-hidden="true" />
      <span>{item.label}</span>
    </Link>
  );
}
