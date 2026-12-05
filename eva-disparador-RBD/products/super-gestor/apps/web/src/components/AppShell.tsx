import {
  Activity,
  BadgeDollarSign,
  Blocks,
  Building2,
  ChevronDown,
  LogOut,
  Menu,
  X,
} from "lucide-react";
import { useEffect, useId, useMemo, useRef, useState, type ReactNode } from "react";
import { NavLink, useLocation, useNavigate } from "react-router-dom";
import { useAuth } from "../auth/AuthProvider";
import { documentTitle } from "../config/branding";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import { BrandMark } from "./BrandMark";
import { planLabel } from "../lib/status-labels";
import { useCanManageStaffAccess } from "../lib/staff-access";
import { buildNavigation, isNavItemActive, resolvePageTitle } from "./navigation";

const platformLinks = [
  { to: "/yatta", label: "Plataforma Yatta", icon: Building2, end: true },
  { to: "/yatta/fabrica", label: "Fábrica de tenants", icon: Blocks, end: false },
  { to: "/yatta/suporte", label: "Suporte Yatta", icon: Activity, end: false },
  { to: "/yatta/faturamento", label: "Faturamento SaaS", icon: BadgeDollarSign, end: false },
];

function initialsOf(name: string) {
  return name
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((part) => part[0]?.toUpperCase())
    .join("");
}

/** Menu do usuário no topo: nome, e-mail e "Sair" (também na demonstração). */
function UserMenu() {
  const { displayName, user, signOut } = useAuth();
  const navigate = useNavigate();
  const [open, setOpen] = useState(false);
  const [leaving, setLeaving] = useState(false);
  const containerRef = useRef<HTMLDivElement>(null);
  const panelId = useId();
  const initials = initialsOf(displayName);

  useEffect(() => {
    if (!open) return;
    const onPointerDown = (event: PointerEvent) => {
      if (!containerRef.current?.contains(event.target as Node)) setOpen(false);
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    document.addEventListener("pointerdown", onPointerDown);
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, [open]);

  async function leave() {
    setLeaving(true);
    try {
      await signOut();
      navigate("/login", { replace: true });
    } finally {
      setLeaving(false);
      setOpen(false);
    }
  }

  return (
    <div className="user-menu" ref={containerRef}>
      <button
        className="user-avatar"
        type="button"
        title={`${displayName} — menu do usuário`}
        aria-label={`Menu do usuário ${displayName}`}
        aria-haspopup="true"
        aria-expanded={open}
        aria-controls={panelId}
        onClick={() => setOpen((current) => !current)}
      >
        {initials || "YT"}
      </button>
      {open && (
        <div className="user-menu-panel" id={panelId}>
          <div className="user-menu-identity">
            <strong>{displayName}</strong>
            {user?.email && <span>{user.email}</span>}
          </div>
          <button
            className="user-menu-action"
            type="button"
            disabled={leaving}
            onClick={() => void leave()}
          >
            <LogOut size={16} aria-hidden="true" />
            {leaving ? "Saindo…" : "Sair"}
          </button>
        </div>
      )}
    </div>
  );
}

export function AppShell({ children }: { children: ReactNode }) {
  const [open, setOpen] = useState(false);
  const [expandedGroups, setExpandedGroups] = useState<Record<string, boolean>>({});
  const location = useLocation();
  const { tenant, hasModule } = useTenantRuntime();
  const { isPlatformMember, user } = useAuth();
  const { canManage: canManageStaff } = useCanManageStaffAccess(tenant.slug, user?.id);
  const { branding } = tenant;
  const isFlow = tenant.product.commercialProductCode === "EVA_FLOW";
  const pathname = location.pathname;
  const title = resolvePageTitle({
    pathname,
    search: location.search,
    hasModule,
    isFlow,
    fallback: branding.shortName,
  });
  const contractedModules = tenant.modules;

  const visibleGroups = useMemo(() => {
    const contracted = new Set(contractedModules);
    return buildNavigation({
      hasModule,
      isFlow,
      isContracted: (module) => hasModule(module) && contracted.has(module),
      canManageStaff,
    });
  }, [canManageStaff, contractedModules, hasModule, isFlow]);
  const isHome = pathname === "/";

  useEffect(() => {
    document.title = documentTitle(branding, isHome ? undefined : title);
  }, [branding, isHome, title]);

  // Fecha o menu do celular ao trocar de página.
  useEffect(() => {
    setOpen(false);
  }, [pathname]);

  // No celular, o menu aberto trava a rolagem da página e fecha com Esc.
  useEffect(() => {
    if (!open) return;
    document.body.classList.add("sidebar-locked");
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    window.addEventListener("keydown", onKeyDown);
    return () => {
      document.body.classList.remove("sidebar-locked");
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [open]);

  return (
    <div className="app-shell">
      <aside
        id="app-sidebar"
        className={`sidebar ${open ? "sidebar-open" : ""}`}
        aria-label={`Menu ${branding.shortName}`}
      >
        <div className="brand">
          <BrandMark branding={branding} />
          <div className="brand-text">
            <strong title={branding.productName}>{branding.shortName}</strong>
            <span>Uma solução Yatta Tecnologia</span>
          </div>
          <button
            className="sidebar-close"
            type="button"
            aria-label="Fechar menu"
            onClick={() => setOpen(false)}
          >
            <X size={20} />
          </button>
        </div>

        <nav className="sidebar-nav" aria-label="Navegação principal">
          {visibleGroups.map((group) => {
            const containsActive = group.items.some((item) => isNavItemActive(item, pathname));
            const expanded =
              Boolean(group.pinned) ||
              (expandedGroups[group.label] ?? (Boolean(group.defaultOpen) || containsActive));
            const listId = `nav-group-${group.label
              .normalize("NFD")
              .replace(/[^\w]+/g, "-")
              .toLowerCase()}`;
            return (
              <section className="nav-group" key={group.label}>
                {group.pinned ? (
                  <p className="nav-group-label">{group.label}</p>
                ) : (
                  <button
                    className="nav-group-toggle"
                    type="button"
                    aria-expanded={expanded}
                    aria-controls={listId}
                    onClick={() =>
                      setExpandedGroups((current) => ({ ...current, [group.label]: !expanded }))
                    }
                  >
                    {group.label}
                    <ChevronDown size={16} aria-hidden="true" />
                  </button>
                )}
                {expanded && (
                  <div className="nav-group-items" id={listId}>
                    {group.items.map((item) => {
                      const Icon = item.icon;
                      return (
                        <NavLink
                          end={item.to === "/"}
                          key={item.to}
                          to={item.to}
                          onClick={() => setOpen(false)}
                          className={({ isActive }) => (isActive ? "nav-link active" : "nav-link")}
                        >
                          <Icon size={18} aria-hidden="true" />
                          <span>{item.label}</span>
                        </NavLink>
                      );
                    })}
                  </div>
                )}
              </section>
            );
          })}
          {isPlatformMember && (
            <section className="nav-group">
              <p className="nav-group-label">Yatta</p>
              <div className="nav-group-items">
                {platformLinks.map((link) => {
                  const Icon = link.icon;
                  return (
                    <NavLink
                      key={link.to}
                      end={link.end}
                      to={link.to}
                      onClick={() => setOpen(false)}
                      className={({ isActive }) => (isActive ? "nav-link active" : "nav-link")}
                    >
                      <Icon size={18} aria-hidden="true" />
                      <span>{link.label}</span>
                    </NavLink>
                  );
                })}
              </div>
            </section>
          )}
        </nav>

        <div className="sidebar-footer">
          <span className="environment-pill">
            {env.useMocks ? "DEMONSTRAÇÃO" : tenant.product.releaseChannel.toUpperCase()}
          </span>
          <small>
            {env.useMocks
              ? "Dados fictícios para apresentação"
              : `${tenant.slug} · ${planLabel(tenant.product.planCode)}`}
          </small>
        </div>
      </aside>

      {open && (
        <button
          className="sidebar-backdrop"
          type="button"
          aria-label="Fechar menu"
          onClick={() => setOpen(false)}
        />
      )}

      <main className="main-area">
        <header className="topbar">
          <button
            className="menu-button"
            type="button"
            aria-label="Abrir menu"
            aria-controls="app-sidebar"
            aria-expanded={open}
            onClick={() => setOpen(true)}
          >
            <Menu size={21} />
          </button>
          {!isHome && (
            <div className="topbar-title">
              <p className="eyebrow">{branding.shortName.toUpperCase()} · YATTA TECNOLOGIA</p>
              <h1>{title}</h1>
            </div>
          )}
          <div className="topbar-actions">
            {env.useMocks && (
              <span
                className="demo-context"
                aria-label="Ambiente de demonstração segura com dados fictícios"
              >
                Demonstração segura
              </span>
            )}
            <UserMenu />
          </div>
        </header>
        <div className="content">{children}</div>
      </main>
    </div>
  );
}
