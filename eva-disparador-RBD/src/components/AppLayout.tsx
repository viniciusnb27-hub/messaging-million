import { useEffect, useMemo, useState } from "react";
import { Outlet, useNavigate } from "react-router-dom";
import { PageErrorBoundary } from "@/components/eva/PageErrorBoundary";
import { Building2, Menu, MoonStar, Search, Settings, SunMedium } from "lucide-react";
import { AppSidebar } from "@/components/AppSidebar";
import {
  StatusBadge,
  evaBrandAssets,
  getEvaRoleLabel,
  getMobileBottomEvaNavItems,
} from "@/components/eva";
import { NavLink } from "@/components/NavLink";
import { Button } from "@/components/ui/button";
import { FinanceReconciliationNavBadge } from "@/components/eva/finance/FinanceReconciliationNavBadge";
import { Input } from "@/components/ui/input";
import { useAuth } from "@/hooks/useAuth";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import {
  ACTIVE_CONTEXT_SYNC_FLAG,
  useActiveEmpresaContextSync,
} from "@/hooks/useActiveEmpresaContextSync";
import { useEmpresaRotulo } from "@/hooks/useEmpresaRotulo";
import { useTheme } from "@/hooks/useTheme";
import { useUserRole } from "@/hooks/useUserRole";
import { searchCLevelFunctions } from "@/lib/eva/c-level-navigation";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { FranquiaAvisosSino } from "@/components/eva/FranquiaAvisosSino";
import { useEvaNavItems } from "@/hooks/useEvaNavItems";
import { useFranquiaAcessoPorFlag } from "@/hooks/useFranquiaAcessoPorFlag";
import {
  mostrarSeletorEmpresa,
  resolveHomePorPerfil,
  rotuloContextoDeTrabalho,
} from "@/lib/eva/menu-por-perfil";
import type { AppRole } from "@/hooks/useUserRole";
import { cn } from "@/lib/utils";
import { EXECUTIVE_PORTAL_NAME, hasExecutiveShellAccess } from "@/lib/eva/c-level-spaces";
import {
  getAvailableEvaWorkContexts,
  getDefaultEvaWorkContext,
  getEvaWorkContextLabel,
  getStoredEvaWorkContext,
  setStoredEvaWorkContext,
  type EvaWorkContext,
} from "@/lib/eva/role-surface-registry";

function getDisplayName(name: unknown, email: string | undefined) {
  if (typeof name === "string" && name.trim()) return name.trim();
  if (email) return email.split("@")[0] ?? "Operador EVA";
  return "Operador EVA";
}

function getInitials(name: string) {
  return (
    name
      .split(" ")
      .filter(Boolean)
      .slice(0, 2)
      .map((part) => part.charAt(0).toUpperCase())
      .join("") || "EV"
  );
}

function AppShellHeader({
  role,
  activeContext,
  availableContexts,
  onContextChange,
  active,
  theme,
  onToggleTheme,
  onOpenMobileMenu,
}: {
  role: AppRole | null;
  activeContext: EvaWorkContext | null;
  availableContexts: EvaWorkContext[];
  onContextChange: (context: EvaWorkContext) => void;
  active: boolean;
  theme: "dark" | "light";
  onToggleTheme: () => void;
  onOpenMobileMenu: () => void;
}) {
  const { user } = useAuth();
  const navigate = useNavigate();
  const runtime = useEvaV11Runtime();
  const [functionSearchOpen, setFunctionSearchOpen] = useState(false);
  const [functionQuery, setFunctionQuery] = useState("");
  const roleLabel = getEvaRoleLabel(role);
  const displayName = getDisplayName(user?.user_metadata?.full_name, user?.email);
  const isLightTheme = theme === "light";
  const functionResults = useMemo(
    () =>
      searchCLevelFunctions(functionQuery, {
        capabilities: runtime.data?.capabilities ?? [],
        ownerCLevel: runtime.data?.ownerCLevel === true,
        featureFlags: runtime.data?.featureFlags,
      }).slice(0, 8),
    [
      functionQuery,
      runtime.data?.capabilities,
      runtime.data?.ownerCLevel,
      runtime.data?.featureFlags,
    ],
  );
  const executiveShellAccess = hasExecutiveShellAccess(role, runtime.data);
  const availableEmpresas = useAvailableEmpresas();
  const empresaName = useEmpresaRotulo();
  // Login único: com a flag ligada, a empresa ativa também fica guardada no servidor.
  useActiveEmpresaContextSync(
    user?.id,
    runtime.data?.featureFlags?.[ACTIVE_CONTEXT_SYNC_FLAG] ? runtime.data.empresaId : undefined,
  );

  // The executive shell is the EVA Flow portal: the browser tab says so too.
  useEffect(() => {
    if (!executiveShellAccess) return;
    const previousTitle = document.title;
    document.title = `${EXECUTIVE_PORTAL_NAME} | EVA`;
    return () => {
      document.title = previousTitle;
    };
  }, [executiveShellAccess]);

  // The "⌘ K" hint in the search box is a real shortcut, not decoration.
  useEffect(() => {
    if (!executiveShellAccess) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        setFunctionSearchOpen((open) => !open);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [executiveShellAccess]);

  return (
    <header className="sticky top-0 z-30 border-b border-primary/10 bg-background/82 backdrop-blur-2xl">
      <div className="mx-auto flex h-16 max-w-[1580px] items-center gap-3 px-4 sm:px-6 lg:h-[78px] lg:px-8">
        <div className="flex min-w-0 items-center gap-2 lg:hidden">
          <Button
            type="button"
            variant="outline"
            size="icon"
            className="size-10 rounded-xl border-border/70 bg-card/80 text-muted-foreground hover:bg-accent hover:text-foreground"
            onClick={onOpenMobileMenu}
            aria-label="Abrir menu"
          >
            <Menu className="size-5" />
          </Button>
          <NavLink
            to="/"
            aria-label="EVA - início"
            className="flex min-w-0 items-center gap-2 rounded-xl px-1 py-1"
            activeClassName=""
          >
            <span className="grid size-8 shrink-0 place-items-center rounded-xl border border-primary/25 bg-primary/10">
              <img src={evaBrandAssets.favicon} alt="" className="size-5 object-contain" />
            </span>
            <span className="truncate text-sm font-semibold text-foreground min-[440px]:inline">
              {executiveShellAccess ? EXECUTIVE_PORTAL_NAME : "EVA"}
            </span>
          </NavLink>
        </div>

        <div className="ml-auto flex min-w-0 items-center gap-2 sm:gap-3">
          {!mostrarSeletorEmpresa(
            runtime.data,
            availableEmpresas.empresas.length,
          ) ? null : executiveShellAccess ? (
            <NavLink
              to="/empresa"
              className="hidden h-10 max-w-56 items-center gap-2 rounded-xl border border-border/70 bg-card/80 px-3 text-sm font-medium text-muted-foreground transition hover:bg-accent hover:text-foreground sm:inline-flex"
              activeClassName="border-primary/35 bg-primary/10 text-foreground"
              aria-label="Abrir a visão da empresa"
            >
              <Building2 className="size-4 shrink-0 text-primary" aria-hidden="true" />
              <span className="truncate">{empresaName ?? "Empresa"}</span>
            </NavLink>
          ) : (
            <span className="hidden h-10 items-center gap-2 px-2 text-sm text-muted-foreground sm:inline-flex">
              <Building2 className="size-4 text-primary" aria-hidden="true" />
              EVA
            </span>
          )}
          <div
            className={cn(
              "relative w-[min(34vw,380px)]",
              executiveShellAccess ? "hidden md:block" : "hidden",
            )}
          >
            <Search
              className="pointer-events-none absolute left-4 top-1/2 size-5 -translate-y-1/2 text-muted-foreground"
              aria-hidden="true"
            />
            {executiveShellAccess ? (
              <button
                type="button"
                className="flex h-12 w-full items-center rounded-[18px] border border-border/70 bg-card/82 pl-12 pr-14 text-left text-sm text-muted-foreground shadow-[inset_0_1px_0_color-mix(in_oklab,var(--background)_72%,white)] transition hover:border-primary/40 hover:text-foreground"
                onClick={() => setFunctionSearchOpen(true)}
                aria-label="Procurar função"
              >
                Procurar função por nome ou intenção...
              </button>
            ) : (
              <Input
                readOnly
                aria-label="Busca global em breve"
                placeholder="Buscar algo..."
                className="h-12 rounded-[18px] border-border/70 bg-card/82 pl-12 pr-14 text-foreground shadow-[inset_0_1px_0_color-mix(in_oklab,var(--background)_72%,white)] placeholder:text-muted-foreground"
              />
            )}
            <kbd className="pointer-events-none absolute right-3 top-1/2 hidden -translate-y-1/2 rounded-lg border border-border/70 bg-muted px-2 py-1 text-xs text-muted-foreground lg:block">
              {typeof navigator !== "undefined" && /Mac|iPhone|iPad/.test(navigator.platform)
                ? "⌘ K"
                : "Ctrl K"}
            </kbd>
            {executiveShellAccess && functionSearchOpen ? (
              <div className="absolute left-0 right-0 top-[calc(100%+0.5rem)] z-50 rounded-2xl border border-border bg-popover p-3 text-popover-foreground shadow-2xl">
                <Input
                  autoFocus
                  value={functionQuery}
                  onChange={(event) => setFunctionQuery(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === "Escape") setFunctionSearchOpen(false);
                  }}
                  placeholder="Ex.: aquecer chip, pipeline, aprovar pagamento, MCP"
                  aria-label="Nome ou intenção da função"
                />
                <div className="mt-2 max-h-72 space-y-1 overflow-y-auto">
                  {functionQuery.trim() && functionResults.length ? (
                    functionResults.map((result) => (
                      <button
                        key={`${result.groupId}:${result.href}`}
                        type="button"
                        className="flex w-full items-center justify-between rounded-xl px-3 py-2 text-left text-sm hover:bg-accent"
                        onClick={() => {
                          setFunctionSearchOpen(false);
                          setFunctionQuery("");
                          navigate(result.href);
                        }}
                      >
                        <span>
                          <span className="block font-medium">{result.label}</span>
                          <span className="block text-xs text-muted-foreground">
                            {result.groupLabel} · {result.description}
                          </span>
                        </span>
                        <span className="ml-3 shrink-0 text-xs text-muted-foreground">
                          {result.availability === "available" ? "Disponível" : "Em preparação"}
                        </span>
                      </button>
                    ))
                  ) : functionQuery.trim() ? (
                    <p className="px-3 py-2 text-xs text-muted-foreground">
                      Nenhuma função autorizada encontrada neste contexto.
                    </p>
                  ) : (
                    <p className="px-3 py-2 text-xs text-muted-foreground">
                      Procure uma capacidade da EVA sem executar nada automaticamente.
                    </p>
                  )}
                </div>
              </div>
            ) : null}
          </div>
          <StatusBadge
            tone={active ? "success" : "warning"}
            className="hidden min-[390px]:inline-flex"
          >
            {activeContext
              ? (rotuloContextoDeTrabalho(activeContext, runtime.data) ??
                getEvaWorkContextLabel(activeContext))
              : role
                ? roleLabel
                : "Carregando…"}
          </StatusBadge>

          {availableContexts.length > 1 ? (
            <label className="hidden items-center gap-2 rounded-xl border border-border/70 bg-card/78 px-3 text-xs text-muted-foreground lg:flex">
              <span>Atuar como</span>
              <select
                value={activeContext ?? ""}
                onChange={(event) => onContextChange(event.target.value as EvaWorkContext)}
                aria-label="Atuar como"
                className="bg-transparent font-medium text-foreground outline-none"
              >
                {availableContexts.map((context) => (
                  <option key={context} value={context}>
                    {rotuloContextoDeTrabalho(context, runtime.data) ??
                      getEvaWorkContextLabel(context)}
                  </option>
                ))}
              </select>
            </label>
          ) : null}

          <FranquiaAvisosSino context={runtime.data} />

          {executiveShellAccess && runtime.data?.ownerCLevel === true ? (
            <NavLink
              to="/sistema/ajustes"
              className="grid size-10 place-items-center rounded-xl border border-border/70 bg-card/78 text-muted-foreground transition hover:bg-accent hover:text-foreground"
              activeClassName="bg-accent text-foreground"
              aria-label="Ajustes da EVA"
              title="Ajustes da EVA"
            >
              <Settings className="size-4" aria-hidden="true" />
            </NavLink>
          ) : null}

          <Button
            type="button"
            variant="outline"
            size="icon"
            className="size-10 rounded-xl border-border/70 bg-card/78 text-muted-foreground hover:bg-accent hover:text-foreground"
            onClick={onToggleTheme}
            aria-label={isLightTheme ? "Ativar modo escuro" : "Ativar modo claro"}
            title={isLightTheme ? "Ativar modo escuro" : "Ativar modo claro"}
          >
            {isLightTheme ? <MoonStar className="size-4" /> : <SunMedium className="size-4" />}
          </Button>
          <NavLink
            to="/settings"
            className="flex items-center gap-3 rounded-xl p-1 pr-1.5 transition hover:bg-accent/80 sm:pr-3"
            activeClassName="bg-accent"
            aria-label="Abrir configurações do perfil"
          >
            <span className="grid size-10 shrink-0 place-items-center rounded-full border border-primary/55 bg-primary text-sm font-semibold text-primary-foreground shadow-[0_8px_24px_color-mix(in_oklab,var(--primary)_26%,transparent)] md:size-12">
              {getInitials(displayName)}
            </span>
            <span className="hidden min-w-0 leading-tight lg:block">
              <span className="block max-w-36 truncate text-sm font-semibold text-foreground">
                {displayName}
              </span>
              <span className="block truncate text-xs text-muted-foreground">Operação EVA</span>
            </span>
          </NavLink>
        </div>
      </div>
    </header>
  );
}

function MobileBottomNav({
  role,
  activeContext,
  executiveShellAccess,
  onOpenMenu,
}: {
  role: AppRole | null;
  activeContext: EvaWorkContext | null;
  executiveShellAccess: boolean;
  onOpenMenu: () => void;
}) {
  const navigationRole = activeContext ?? role;
  const { roles } = useUserRole();
  const items = useEvaNavItems(
    navigationRole === "seller" || navigationRole === "supervisor" ? navigationRole : role,
    roles,
    executiveShellAccess,
    activeContext,
  );
  const mobileItems = getMobileBottomEvaNavItems(
    navigationRole === "seller" || navigationRole === "supervisor" ? navigationRole : role,
    executiveShellAccess,
    activeContext,
    items,
  );

  return (
    <nav
      className="fixed inset-x-0 bottom-0 z-40 border-t border-primary/15 bg-sidebar/95 px-2 pb-[calc(0.5rem+env(safe-area-inset-bottom))] pt-2 shadow-[0_-12px_36px_rgba(0,0,0,0.18)] backdrop-blur-2xl lg:hidden"
      aria-label="Navegação principal mobile"
    >
      <div className="grid min-h-16 grid-cols-5 gap-1">
        {mobileItems.map((item) => {
          const primaryAction = item.href === "/blasts";

          return (
            <NavLink
              key={item.href}
              to={item.href}
              className={cn(
                "relative flex min-h-14 flex-col items-center justify-center gap-1 rounded-2xl text-[11px] font-medium text-sidebar-foreground/64 transition hover:text-sidebar-foreground",
                primaryAction && "-mt-5 pt-0",
              )}
              activeClassName={cn(
                !primaryAction && "bg-primary/16 text-sidebar-accent-foreground",
                primaryAction && "text-sidebar-accent-foreground",
              )}
            >
              {primaryAction ? (
                <span className="grid size-12 place-items-center rounded-[18px] border border-primary/55 bg-primary text-primary-foreground shadow-[0_10px_28px_color-mix(in_oklab,var(--primary)_30%,transparent)]">
                  <item.icon className="size-5" aria-hidden="true" />
                </span>
              ) : (
                <item.icon className="size-5" aria-hidden="true" />
              )}
              <span>{item.title}</span>
              <FinanceReconciliationNavBadge item={item} className="absolute right-3 top-1" />
            </NavLink>
          );
        })}
        <Button
          type="button"
          variant="ghost"
          className="flex min-h-14 flex-col items-center justify-center gap-1 rounded-2xl text-[11px] font-medium text-sidebar-foreground/64 hover:bg-foreground/[0.04] hover:text-sidebar-foreground"
          onClick={onOpenMenu}
          aria-label="Abrir menu completo"
        >
          <Menu className="size-5" aria-hidden="true" />
          <span>Mais</span>
        </Button>
      </div>
    </nav>
  );
}

export function AppLayout() {
  const navigate = useNavigate();
  const { user } = useAuth();
  const { active, role, roles } = useUserRole();
  const runtime = useEvaV11Runtime();
  const franquiaAcesso = useFranquiaAcessoPorFlag(runtime.data);
  const executiveShellAccess = hasExecutiveShellAccess(role, runtime.data);
  const availableContexts = getAvailableEvaWorkContexts(roles, role);
  const [activeContext, setActiveContext] = useState<EvaWorkContext | null>(() =>
    getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(user?.id)),
  );
  const { theme, setTheme } = useTheme();
  const [mobileMenuOpen, setMobileMenuOpen] = useState(false);
  const toggleTheme = () => setTheme(theme === "light" ? "dark" : "light");

  useEffect(() => {
    const nextContext = getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(user?.id));
    setActiveContext(nextContext);
  }, [role, roles, user?.id]);

  const handleContextChange = (nextContext: EvaWorkContext) => {
    if (!availableContexts.includes(nextContext)) return;
    setActiveContext(nextContext);
    setStoredEvaWorkContext(user?.id, nextContext);
    if (!runtime.data) return;
    navigate(
      resolveHomePorPerfil({
        role,
        isCLevel: roles.includes("c_level"),
        context: runtime.data,
        activeContext: nextContext,
        acesso: franquiaAcesso.data,
        escolhaExplicita: true,
      }),
    );
  };

  return (
    <div className="min-h-svh overflow-x-clip bg-transparent">
      <a
        href="#main-content"
        className="sr-only fixed left-4 top-4 z-50 rounded-xl border border-border bg-card px-3 py-2 text-sm font-medium text-foreground shadow-xl focus:not-sr-only focus:outline-none focus:ring-2 focus:ring-ring"
      >
        Pular para o conteúdo principal
      </a>
      <AppSidebar
        role={role}
        roles={roles}
        activeContext={activeContext}
        executiveShellAccess={executiveShellAccess}
        mobileOpen={mobileMenuOpen}
        onMobileOpenChange={setMobileMenuOpen}
      />
      <div className="min-h-svh lg:pl-[144px] xl:pl-[160px]">
        <AppShellHeader
          role={role}
          activeContext={activeContext}
          availableContexts={availableContexts}
          onContextChange={handleContextChange}
          active={active}
          theme={theme}
          onToggleTheme={toggleTheme}
          onOpenMobileMenu={() => setMobileMenuOpen(true)}
        />
        <main
          id="main-content"
          tabIndex={-1}
          className="mx-auto min-h-[calc(100svh-4rem)] w-full max-w-[1580px] px-4 py-7 pb-[calc(6.75rem+env(safe-area-inset-bottom))] sm:px-6 lg:min-h-[calc(100svh-78px)] lg:px-8 lg:py-8 lg:pb-9"
        >
          <PageErrorBoundary>
            <Outlet />
          </PageErrorBoundary>
        </main>
      </div>
      <MobileBottomNav
        role={role}
        activeContext={activeContext}
        executiveShellAccess={executiveShellAccess}
        onOpenMenu={() => setMobileMenuOpen(true)}
      />
    </div>
  );
}
