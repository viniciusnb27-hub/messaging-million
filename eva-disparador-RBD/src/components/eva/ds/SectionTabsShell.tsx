import type { ReactNode } from "react";
import { NavLink, useLocation } from "react-router-dom";
import { cn } from "@/lib/utils";

export type SectionTab = { label: string; href: string; end: boolean };

/**
 * Casca de abas por rota (Gestão MobiPedidos, Gestão da Clínica...). Cada aba é uma rota, então o
 * link direto abre a aba certa. Cada área passa a própria lista de abas.
 */
export function SectionTabsShell({
  tabs,
  ariaLabel,
  children,
}: {
  tabs: readonly SectionTab[];
  ariaLabel: string;
  children: ReactNode;
}) {
  const { pathname } = useLocation();
  return (
    <div className="space-y-6">
      <nav aria-label={ariaLabel} className="-mx-4 overflow-x-auto px-4 sm:mx-0 sm:px-0">
        <ul className="flex min-w-max gap-1 rounded-2xl border border-border/70 bg-card/50 p-1">
          {tabs.map((tab) => (
            <li key={tab.href}>
              <NavLink
                to={tab.href}
                end={tab.end}
                aria-current={
                  (tab.end ? pathname === tab.href : pathname.startsWith(tab.href))
                    ? "page"
                    : undefined
                }
                className={({ isActive }) =>
                  cn(
                    "inline-flex min-h-11 items-center rounded-xl px-4 text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
                    isActive
                      ? "bg-primary text-primary-foreground"
                      : "text-muted-foreground hover:bg-muted hover:text-foreground",
                  )
                }
              >
                {tab.label}
              </NavLink>
            </li>
          ))}
        </ul>
      </nav>
      {children}
    </div>
  );
}
