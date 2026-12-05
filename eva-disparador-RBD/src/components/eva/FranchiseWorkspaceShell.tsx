import type { ReactNode } from "react";
import {
  BarChart3,
  Building2,
  CircleDollarSign,
  HandCoins,
  LayoutDashboard,
  ShoppingCart,
  UsersRound,
  WalletCards,
} from "lucide-react";
import {
  DomainWorkspaceShell,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";

export const FRANCHISE_WORKSPACE_NAVIGATION: readonly DomainNavigationItem[] = [
  { label: "Visão geral", href: "/franquia", icon: LayoutDashboard, moduleKey: "franchise.home" },
  { label: "Leads", href: "/franquia/leads", icon: HandCoins, moduleKey: "franchise.leads" },
  {
    label: "Clientes",
    href: "/franquia/clientes",
    icon: Building2,
    moduleKey: "franchise.customers",
  },
  { label: "Equipe", href: "/franquia/equipe", icon: UsersRound, moduleKey: "franchise.team" },
  { label: "Vender", href: "/franquia/vender", icon: ShoppingCart, moduleKey: "franchise.sell" },
  {
    label: "Comissão",
    href: "/franquia/comissao",
    icon: CircleDollarSign,
    moduleKey: "franchise.commission",
  },
  {
    label: "Financeiro",
    href: "/franquia/financeiro",
    icon: WalletCards,
    moduleKey: "franchise.finance",
  },
  { label: "BI da unidade", href: "/franquia/bi", icon: BarChart3, moduleKey: "franchise.bi" },
];

/**
 * Menu da franquia com as telas unificadas (flag eva.franquia_telas_unificadas): Clientes é a
 * carteira do CRM, Comissão entra no Financeiro e o BI sai do menu. As rotas antigas continuam.
 */
export function franchiseNavigationUnificada(
  items: readonly DomainNavigationItem[],
): DomainNavigationItem[] {
  return items
    .filter((item) => item.href !== "/franquia/comissao" && item.href !== "/franquia/bi")
    .map((item) => {
      if (item.href === "/franquia/clientes") return { ...item, href: "/crm/clientes" };
      if (item.href === "/franquia/financeiro") return { ...item, label: "Financeiro e comissão" };
      if (item.href === "/franquia/vender") return { ...item, label: "Tabela de preços" };
      return item;
    });
}

export function FranchiseWorkspaceShell({ children }: { children: ReactNode }) {
  const franquia = useFranquiaTelasUnificadas();
  const items = franquia.ativo
    ? franchiseNavigationUnificada(FRANCHISE_WORKSPACE_NAVIGATION)
    : FRANCHISE_WORKSPACE_NAVIGATION;
  return (
    <DomainWorkspaceShell label="Espaço da franquia" items={items}>
      {children}
    </DomainWorkspaceShell>
  );
}
