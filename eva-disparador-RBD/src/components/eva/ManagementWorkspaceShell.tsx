import type { ReactNode } from "react";
import { Building2, FileText, KeyRound, UsersRound } from "lucide-react";
import {
  DomainWorkspaceShell,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";

// Empresa = gestão do negócio (decisão do dono de 26/10): dados, equipe, usuários e revendas.
// Metas, BI executivo e Academy saíram deste menu; as rotas continuam abrindo por endereço.
export const MANAGEMENT_WORKSPACE_NAVIGATION: readonly DomainNavigationItem[] = [
  { label: "Visão geral", href: "/empresa", icon: Building2, moduleKey: "management.home" },
  {
    label: "Dados da empresa",
    href: "/empresa/dados",
    icon: FileText,
    moduleKey: "management.home",
  },
  {
    label: "Equipe e revendas",
    href: "/gestao/equipe",
    icon: UsersRound,
    moduleKey: "management.team",
  },
  { label: "Usuários", href: "/admin/users", icon: KeyRound, moduleKey: "management.home" },
  // A EVA é central e vende por revendas; "franquia" era o modelo white label
  // abandonado. A rota /gestao/franquias continua registrada, fora do menu.
];

export function ManagementWorkspaceShell({ children }: { children: ReactNode }) {
  return (
    <DomainWorkspaceShell label="Empresa" items={MANAGEMENT_WORKSPACE_NAVIGATION}>
      {children}
    </DomainWorkspaceShell>
  );
}
