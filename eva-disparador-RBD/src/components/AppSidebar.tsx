import { useState } from "react";
import { Link, useLocation } from "react-router-dom";
import { LogOut, Menu, type LucideIcon } from "lucide-react";
import { NavLink } from "@/components/NavLink";
import { evaBrandAssets, getDesktopEvaNavItems, getEvaRoleLabel } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { FinanceReconciliationNavBadge } from "@/components/eva/finance/FinanceReconciliationNavBadge";
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetHeader,
  SheetTitle,
} from "@/components/ui/sheet";
import { useAuth } from "@/hooks/useAuth";
import { useEvaNavItems } from "@/hooks/useEvaNavItems";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { rotuloContextoDeTrabalho } from "@/lib/eva/menu-por-perfil";
import type { AppRole } from "@/hooks/useUserRole";
import { cn } from "@/lib/utils";
import { EXECUTIVE_PORTAL_NAME } from "@/lib/eva/c-level-spaces";
import {
  getEvaRoleSurfaceHome,
  getEvaWorkContextLabel,
  type EvaWorkContext,
} from "@/lib/eva/role-surface-registry";

type NavLinkItem = ReturnType<typeof getDesktopEvaNavItems>[number] & { icon: LucideIcon };
// O Éden virou capítulo do Manual (decisão do dono, 26/10): não há mais item "Éden" no menu;
// "/eden" redireciona para o capítulo "Como a Eva é construída e publicada".
type NavigationListProps = {
  items: NavLinkItem[];
  variant: "rail" | "drawer";
  onNavigate?: () => void;
};

function NavigationList({ items, variant, onNavigate }: NavigationListProps) {
  const isRail = variant === "rail";
  return (
    <nav
      className={cn("flex flex-col", isRail ? "gap-2.5" : "gap-1.5")}
      aria-label="Navegação principal"
    >
      {items.map((item) => (
        <NavLink
          key={item.href}
          to={item.href}
          onClick={onNavigate}
          aria-label={item.title}
          className={cn(
            "group relative border border-transparent transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring",
            isRail
              ? "flex min-h-[70px] flex-col items-center justify-center gap-2 rounded-[20px] px-2 text-center text-[0.66rem] font-medium leading-tight text-sidebar-foreground/62 hover:border-sidebar-border hover:bg-sidebar-foreground/[0.04] hover:text-sidebar-foreground"
              : "flex min-h-12 items-center gap-3 rounded-2xl px-4 text-sm font-medium text-sidebar-foreground/70 hover:border-sidebar-border hover:bg-sidebar-foreground/[0.04] hover:text-sidebar-foreground",
          )}
          activeClassName="border-primary/55 bg-primary/16 text-sidebar-foreground shadow-[0_0_34px_color-mix(in_oklab,var(--primary)_38%,transparent)]"
        >
          <item.icon
            className={cn(
              "shrink-0 transition group-hover:text-primary",
              isRail ? "size-[1.3rem]" : "size-5 text-primary",
            )}
            aria-hidden="true"
          />
          <span>{item.title}</span>
          <FinanceReconciliationNavBadge
            item={item}
            className={isRail ? "absolute right-2 top-2" : "ml-auto"}
          />
        </NavLink>
      ))}
    </nav>
  );
}

type AppSidebarProps = {
  role: AppRole | null;
  roles?: AppRole[];
  activeContext?: EvaWorkContext | null;
  executiveShellAccess: boolean;
  mobileOpen: boolean;
  onMobileOpenChange: (open: boolean) => void;
};

export function AppSidebar({
  role,
  roles,
  activeContext,
  executiveShellAccess,
  mobileOpen,
  onMobileOpenChange,
}: AppSidebarProps) {
  const { signOut } = useAuth();
  const location = useLocation();
  const [moreOpen, setMoreOpen] = useState(false);
  const navigationRole = activeContext ?? role;
  const runtime = useEvaV11Runtime();
  const items = useEvaNavItems(
    navigationRole === "seller" || navigationRole === "supervisor" ? navigationRole : role,
    roles,
    executiveShellAccess,
    activeContext,
  );
  // The executive rail is stable: the same six spaces on every screen.
  const contextualItems = items;
  const isExecutive = executiveShellAccess;
  const railItems = isExecutive ? contextualItems : contextualItems.slice(0, 5);
  const railHrefs = new Set(railItems.map((item) => item.href));
  const moreItems = contextualItems.filter((item) => !railHrefs.has(item.href));
  const moreIsActive = moreItems.some(
    (item) => location.pathname === item.href || location.pathname.startsWith(`${item.href}/`),
  );
  const drawerOpen = mobileOpen || moreOpen;
  const roleLabel = getEvaRoleLabel(role);

  const closeDrawer = () => {
    setMoreOpen(false);
    onMobileOpenChange(false);
  };
  const handleDrawerOpenChange = (open: boolean) => {
    if (!open) closeDrawer();
    else if (mobileOpen) onMobileOpenChange(true);
    else setMoreOpen(true);
  };
  const handleSignOut = () => {
    closeDrawer();
    void signOut();
  };
  const homeHref =
    role === "client"
      ? "/cliente/saude"
      : role === "franchise_manager"
        ? "/franquia"
        : activeContext
          ? getEvaRoleSurfaceHome(roles, role, activeContext)
          : "/dashboard";
  const contextLabel = activeContext
    ? (rotuloContextoDeTrabalho(activeContext, runtime.data) ??
      getEvaWorkContextLabel(activeContext))
    : roleLabel;

  return (
    <>
      <aside className="fixed inset-y-3 left-2 z-40 hidden w-[120px] flex-col rounded-[32px] border border-sidebar-border bg-sidebar/94 p-2 text-sidebar-foreground shadow-[0_24px_90px_rgba(0,0,0,0.42)] backdrop-blur-2xl lg:flex xl:left-3">
        <div className="flex justify-center pb-4 pt-1">
          <Link
            to={homeHref}
            aria-label="EVA - início"
            className="flex h-[82px] w-full items-center justify-center rounded-[28px] border border-primary/18 bg-sidebar-accent/60 px-3 shadow-[0_0_60px_color-mix(in_oklab,var(--primary)_18%,transparent)] transition hover:border-primary/40 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary"
          >
            <img
              src={evaBrandAssets.wordmarkWhite}
              alt=""
              className="h-8 w-auto max-w-[76px] object-contain"
              draggable={false}
            />
          </Link>
        </div>
        <div className="min-h-0 flex-1 overflow-y-auto [scrollbar-width:none]">
          <NavigationList items={railItems} variant="rail" />
        </div>
        <div className="space-y-2 border-t border-sidebar-border pt-3">
          {moreItems.length ? (
            <Button
              type="button"
              variant="ghost"
              className={cn(
                "mx-auto flex min-h-[58px] w-full flex-col gap-1 rounded-[18px] px-2 text-[0.65rem] font-medium text-sidebar-foreground/62 hover:bg-sidebar-foreground/[0.04] hover:text-sidebar-foreground",
                moreIsActive && "bg-primary/16 text-sidebar-foreground ring-1 ring-primary/25",
              )}
              onClick={() => setMoreOpen(true)}
              aria-label="Abrir demais hubs"
            >
              <Menu className="size-5" aria-hidden="true" />
              <span>Mais</span>
            </Button>
          ) : null}
          <Button
            type="button"
            variant="ghost"
            className="mx-auto flex min-h-[54px] w-full flex-col gap-1 rounded-[18px] px-2 text-[0.65rem] font-medium text-sidebar-foreground/62 hover:bg-sidebar-foreground/[0.04] hover:text-sidebar-foreground"
            onClick={handleSignOut}
            aria-label="Sair da conta"
          >
            <LogOut className="size-4" aria-hidden="true" />
            <span>Sair</span>
          </Button>
        </div>
      </aside>

      <Sheet open={drawerOpen} onOpenChange={handleDrawerOpenChange}>
        <SheetContent
          side="left"
          className="w-[min(88vw,340px)] border-sidebar-border bg-sidebar p-0 text-sidebar-foreground"
        >
          <SheetHeader className="border-b border-sidebar-border px-6 pb-5 pt-6 text-left">
            <SheetTitle className="flex items-center gap-3 text-sidebar-foreground">
              <span className="grid h-12 w-[7.25rem] shrink-0 place-items-center rounded-2xl border border-primary/20 bg-sidebar-accent/60 px-3">
                <img
                  src={evaBrandAssets.wordmarkWhite}
                  alt=""
                  className="h-6 w-auto object-contain"
                />
              </span>
              {isExecutive ? EXECUTIVE_PORTAL_NAME : "EVA"}
            </SheetTitle>
            <SheetDescription className="text-sidebar-foreground/60">
              {activeContext
                ? `Espaço de trabalho: ${contextLabel}.`
                : `Cockpits disponíveis para ${roleLabel.toLowerCase()}.`}
            </SheetDescription>
          </SheetHeader>
          <div className="flex h-full flex-col overflow-y-auto px-4 py-5 pb-28">
            <NavigationList items={contextualItems} variant="drawer" onNavigate={closeDrawer} />
            <p className="mt-5 border-t border-sidebar-border px-4 pt-5 text-xs leading-5 text-sidebar-foreground/45">
              Ferramentas específicas ficam dentro do cockpit correspondente. Isso evita autoridades
              visuais duplicadas.
            </p>
            <Button
              type="button"
              variant="outline"
              className="mt-5 min-h-12 justify-start rounded-2xl border-sidebar-border bg-sidebar-foreground/[0.03] text-sidebar-foreground hover:bg-sidebar-foreground/[0.08]"
              onClick={handleSignOut}
            >
              <LogOut className="size-4" aria-hidden="true" /> Sair da conta
            </Button>
          </div>
        </SheetContent>
      </Sheet>
    </>
  );
}
