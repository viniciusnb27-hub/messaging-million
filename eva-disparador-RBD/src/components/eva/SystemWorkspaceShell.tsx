import type { ReactNode } from "react";
import { Activity, Bot, BookOpen, Cpu, Plug, Smartphone } from "lucide-react";
import {
  DomainWorkspaceShell,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";
import { useUserRole } from "@/hooks/useUserRole";

// Submenu do Sistema EVA (tudo que é tecnológico). Telas do Sistema nunca mostram o menu
// da Empresa (pedido 18 do dono, 26/10).
export const SYSTEM_WORKSPACE_NAVIGATION: readonly DomainNavigationItem[] = [
  { label: "Visão geral", href: "/sistema", icon: Cpu },
  { label: "Saúde", href: "/sistema/saude", icon: Activity },
  { label: "Integrações", href: "/integracoes", icon: Plug },
  { label: "Flow e Agentes", href: "/fluxos", icon: Bot },
  { label: "Chips", href: "/devices", icon: Smartphone },
  { label: "Manual", href: "/sistema/manual", icon: BookOpen },
];

/** Só a Diretoria vê o submenu; outros perfis que abrem a tela (ex.: Agentes) veem só o conteúdo. */
export function SystemWorkspaceShell({ children }: { children: ReactNode }) {
  const { isCLevel, isAdmin } = useUserRole();
  if (!isCLevel && !isAdmin) return <>{children}</>;
  return (
    <DomainWorkspaceShell label="Sistema EVA" items={SYSTEM_WORKSPACE_NAVIGATION}>
      {children}
    </DomainWorkspaceShell>
  );
}
