import type { ReactNode } from "react";
import {
  BarChart3,
  BrainCircuit,
  CalendarClock,
  CircleDollarSign,
  FileBarChart2,
  Landmark,
  ReceiptText,
  Scale,
  ShieldCheck,
  WalletCards,
} from "lucide-react";
import { Link, useLocation } from "react-router-dom";
import { FranquiaFinanceiroGuard } from "@/components/eva/FranquiaFinanceiroGuard";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";
import {
  canAccessFinanceWorkspaceRoute,
  type FinanceWorkspaceRouteKey,
} from "@/lib/eva/v11/finance-workspace";
import { cn } from "@/lib/utils";

type FinanceNavigationItem = {
  label: string;
  href: string;
  routeKey: FinanceWorkspaceRouteKey;
  icon: typeof WalletCards;
  match?: (pathname: string) => boolean;
};

const financeNavigation: readonly FinanceNavigationItem[] = [
  {
    label: "Visão financeira",
    href: "/financeiro",
    routeKey: "finance.management",
    icon: BarChart3,
    // /financeiro é prefixo de todas as outras abas: só a rota exata marca a Visão financeira.
    match: (pathname) => pathname === "/financeiro",
  },
  {
    label: "Saldos",
    href: "/financeiro/saldos",
    routeKey: "finance.balance",
    icon: WalletCards,
  },
  {
    label: "Fluxo de caixa",
    href: "/financeiro/fluxo-caixa",
    routeKey: "finance.cash",
    icon: WalletCards,
  },
  {
    label: "Receber",
    href: "/financeiro/operacao/receber",
    routeKey: "finance.operation",
    icon: CircleDollarSign,
  },
  {
    label: "Pagar",
    href: "/financeiro/operacao/pagar",
    routeKey: "finance.operation",
    icon: ReceiptText,
  },
  {
    label: "Dívidas",
    href: "/financeiro/dividas",
    routeKey: "finance.debts",
    icon: Landmark,
  },
  {
    label: "Orçamento",
    href: "/financeiro/orcamento",
    routeKey: "finance.budget",
    icon: CalendarClock,
  },
  {
    label: "Planejamento IA",
    href: "/financeiro/planejamento",
    routeKey: "finance.planning",
    icon: BrainCircuit,
  },
  {
    label: "DRE",
    href: "/financeiro/dre",
    routeKey: "finance.dre",
    icon: FileBarChart2,
  },
  {
    label: "Notas fiscais",
    href: "/financeiro/notas-fiscais",
    routeKey: "finance.nfse",
    icon: ReceiptText,
  },
  {
    label: "Estrutura",
    href: "/financeiro/centros",
    routeKey: "finance.centers",
    icon: Scale,
  },
  {
    label: "Aprovações",
    href: "/financeiro/operacao/aprovacoes",
    routeKey: "finance.operation",
    icon: ShieldCheck,
  },
];

function financeSearch(search: string) {
  const input = new URLSearchParams(search);
  const output = new URLSearchParams();
  for (const key of ["period", "dias", "unidade", "scope", "scenario"]) {
    const value = input.get(key);
    if (value) output.set(key, value);
  }
  const encoded = output.toString();
  return encoded ? `?${encoded}` : "";
}

function isCurrent(item: FinanceNavigationItem, pathname: string) {
  if (item.match) return item.match(pathname);
  return pathname === item.href || pathname.startsWith(`${item.href}/`);
}

/**
 * Local finance navigation. It mirrors access gates for wayfinding only;
 * route guards and database/RPC authorization remain the source of truth.
 */
export function FinanceWorkspaceShell({ children }: { children: ReactNode }) {
  const runtime = useEvaV11Runtime();
  const location = useLocation();
  const query = financeSearch(location.search);
  // Rotas escondidas por decisão do dono (hidden-workspaces) redirecionam para a Visão financeira:
  // não oferecer o link, senão o clique parece tela quebrada.
  const visibleItems = financeNavigation.filter(
    (item) =>
      !isHiddenWorkspaceHref(item.href) &&
      canAccessFinanceWorkspaceRoute(runtime.data, item.routeKey),
  );

  return (
    <FranquiaFinanceiroGuard
      roles={runtime.data?.roles ?? []}
      ownerCLevel={Boolean(runtime.data?.ownerCLevel)}
      carregando={Boolean(runtime.isLoading)}
    >
      <div className="space-y-4 lg:space-y-0">
        <nav
          aria-label="Navegação financeira"
          className="-mx-4 overflow-x-auto border-y border-border/70 bg-card/50 px-4 py-2 sm:-mx-6 sm:px-6 lg:hidden"
        >
          <div className="flex min-w-max items-center gap-1">
            {visibleItems.map((item) => (
              <FinanceNavLink
                key={item.label}
                item={item}
                query={query}
                current={isCurrent(item, location.pathname)}
                compact
              />
            ))}
          </div>
        </nav>

        <div className="lg:grid lg:grid-cols-[13.5rem_minmax(0,1fr)] lg:gap-7 xl:grid-cols-[14.5rem_minmax(0,1fr)]">
          <aside className="hidden lg:block">
            <nav
              aria-label="Navegação financeira"
              className="sticky top-[6.25rem] space-y-1 rounded-[1.5rem] border border-border/70 bg-card/45 p-2"
            >
              <p className="px-3 pb-2 pt-2 text-[0.68rem] font-semibold uppercase tracking-[0.18em] text-muted-foreground">
                Financeiro
              </p>
              {visibleItems.map((item) => (
                <FinanceNavLink
                  key={item.label}
                  item={item}
                  query={query}
                  current={isCurrent(item, location.pathname)}
                />
              ))}
            </nav>
          </aside>
          <div className="min-w-0">{children}</div>
        </div>
      </div>
    </FranquiaFinanceiroGuard>
  );
}

function FinanceNavLink({
  item,
  query,
  current,
  compact = false,
}: {
  item: FinanceNavigationItem;
  query: string;
  current: boolean;
  compact?: boolean;
}) {
  const Icon = item.icon;
  return (
    <Link
      to={`${item.href}${query}`}
      aria-current={current ? "page" : undefined}
      className={cn(
        "flex items-center gap-2 rounded-xl text-sm font-medium transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
        compact
          ? "min-h-10 whitespace-nowrap px-3 text-muted-foreground hover:bg-muted hover:text-foreground"
          : "min-h-11 px-3 text-muted-foreground hover:bg-muted hover:text-foreground",
        current &&
          "bg-primary/12 text-primary shadow-[inset_0_0_0_1px_color-mix(in_oklab,var(--primary)_28%,transparent)]",
      )}
    >
      <Icon className="size-4 shrink-0" aria-hidden="true" />
      <span>{item.label}</span>
    </Link>
  );
}
