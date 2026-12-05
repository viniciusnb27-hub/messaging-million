import type { ReactNode } from "react";
import {
  Database,
  FlaskConical,
  Handshake,
  Inbox,
  ListChecks,
  Sun,
  UsersRound,
  FileSignature,
} from "lucide-react";
import {
  DomainWorkspaceShell,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { useUserRole } from "@/hooks/useUserRole";
import { foraDoMenuDaFranquia } from "@/lib/eva/franquia-telas";
import { isDemoScreenHref } from "@/lib/eva/demo-screens";
import { isTelaPessoalDeVendedor } from "@/lib/eva/diretoria-telas-pessoais";

const CRM_WORKSPACE_NAVIGATION_ITEMS: readonly DomainNavigationItem[] = [
  {
    label: "Clientes",
    href: "/crm/clientes",
    icon: UsersRound,
    surfaceKey: "seller.customers",
    group: "Operar",
  },
  { label: "Pipeline", href: "/crm", icon: ListChecks, group: "Operar" },
  { label: "Inbox", href: "/inbox", icon: Inbox, group: "Operar" },
  { label: "Meu Dia", href: "/crm/meu-dia", icon: Sun, moduleKey: "seller.home", group: "Operar" },
  {
    label: "Minhas vendas",
    href: "/crm/vendas",
    icon: FileSignature,
    surfaceKey: "seller.sales",
    group: "Operar",
  },
  {
    label: "Aquisição",
    href: "/crm/aquisicao",
    icon: FlaskConical,
    group: "Crescer",
    hiddenInContexts: ["seller"],
  },
  {
    label: "Lead Vault",
    href: "/crm/lead-vault",
    icon: Database,
    group: "Crescer",
    hiddenInContexts: ["seller"],
  },
  {
    label: "Campanhas",
    href: "/campaigns",
    icon: FlaskConical,
    group: "Crescer",
    hiddenInContexts: ["seller"],
  },
  {
    label: "Parceiros",
    href: "/crm/parceiros",
    icon: Handshake,
    group: "Crescer",
    hiddenInContexts: ["seller"],
  },
];

export const CRM_WORKSPACE_NAVIGATION: readonly DomainNavigationItem[] =
  CRM_WORKSPACE_NAVIGATION_ITEMS.filter((item) => !isDemoScreenHref(item.href));

/**
 * Quem é da franquia (flag eva.franquia_telas_unificadas): sem as telas de crescimento da Yatta
 * (Aquisição, Lead Vault, Campanhas, Parceiros) e sem a trava por contexto "Atuar como" em
 * Clientes e Minhas vendas, que mandava a pessoa de volta para o Meu Dia.
 */
export function crmNavigationParaFranquia(
  items: readonly DomainNavigationItem[],
): DomainNavigationItem[] {
  return items
    .filter((item) => !foraDoMenuDaFranquia(item.href))
    .map((item) => {
      if (item.href !== "/crm/clientes" && item.href !== "/crm/vendas") return item;
      return { ...item, surfaceKey: undefined };
    });
}

export function CrmWorkspaceShell({ children }: { children: ReactNode }) {
  const { isCLevel } = useUserRole();
  const franquia = useFranquiaTelasUnificadas();
  const items = isCLevel
    ? [
        // A Diretoria administra e não vende: sem Meu Dia nem Minhas vendas (26/10).
        ...CRM_WORKSPACE_NAVIGATION.filter((item) => !isTelaPessoalDeVendedor(item.href)),
      ]
    : franquia.ativo
      ? crmNavigationParaFranquia(CRM_WORKSPACE_NAVIGATION)
      : CRM_WORKSPACE_NAVIGATION;

  return (
    <DomainWorkspaceShell label="Clientes e Vendas" items={items}>
      {children}
    </DomainWorkspaceShell>
  );
}
