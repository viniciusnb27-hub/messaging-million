import type { ReactNode } from "react";
import {
  BarChart3,
  Briefcase,
  GraduationCap,
  LayoutDashboard,
  ShoppingCart,
  UsersRound,
  Building2,
} from "lucide-react";
import {
  DomainWorkspaceShell,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";

export const SUPERVISOR_WORKSPACE_NAVIGATION: readonly DomainNavigationItem[] = [
  {
    label: "Visão geral",
    href: "/supervisao",
    icon: LayoutDashboard,
    surfaceKey: "supervisor.home",
  },
  {
    label: "Trabalho",
    href: "/supervisao/trabalho",
    icon: Briefcase,
    surfaceKey: "supervisor.work",
  },
  { label: "Equipe", href: "/supervisao/equipe", icon: UsersRound, surfaceKey: "supervisor.team" },
  {
    label: "Clientes",
    href: "/supervisao/clientes",
    icon: Building2,
    surfaceKey: "supervisor.customers",
  },
  {
    label: "Vendas",
    href: "/supervisao/vendas",
    icon: ShoppingCart,
    surfaceKey: "supervisor.sales",
  },
  {
    label: "Resultados",
    href: "/supervisao/resultados",
    icon: BarChart3,
    surfaceKey: "supervisor.results",
  },
  {
    label: "Academy",
    href: "/academy",
    icon: GraduationCap,
    surfaceKey: "supervisor.academy",
  },
];

export function SupervisorWorkspaceShell({ children }: { children: ReactNode }) {
  return (
    <DomainWorkspaceShell label="Espaço da supervisão" items={SUPERVISOR_WORKSPACE_NAVIGATION}>
      {children}
    </DomainWorkspaceShell>
  );
}
