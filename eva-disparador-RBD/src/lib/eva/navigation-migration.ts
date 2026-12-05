import type { AppRole } from "@/hooks/useUserRole";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";

export type EvaNavigationHub =
  | "cockpit"
  | "customers"
  | "operations"
  | "products"
  | "people"
  | "finance"
  | "automation"
  | "governance";

export type EvaPreservedTool = {
  legacyLabel: string;
  legacyPath: string;
  hub: EvaNavigationHub;
  canonicalLabel: string;
  canonicalPath: string;
  roles: AppRole[];
  note: string;
};

const executives: AppRole[] = ["admin", "c_level"];
const generalLegacy: AppRole[] = [
  "admin",
  "c_level",
  "moderator",
  "user",
  "sales_manager",
  "franchise_manager",
];
const generalLegacyWithoutAdmin: AppRole[] = [
  "c_level",
  "moderator",
  "user",
  "sales_manager",
  "franchise_manager",
];

/**
 * Migration contract from the production legacy global menu to EVA OS hubs.
 * `roles` intentionally mirrors historical menu visibility; this layer may
 * preserve or reduce discoverability, but it must never expand privilege.
 * Backend capability/RLS remains authoritative for every route.
 */
export const EVA_PRESERVED_TOOLS: EvaPreservedTool[] = [
  {
    legacyLabel: "Dashboard",
    legacyPath: "/dashboard",
    hub: "cockpit",
    canonicalLabel: "Dashboard operacional",
    canonicalPath: "/dashboard/operacional",
    roles: [...generalLegacy, "supervisor"],
    note: "Compatibilidade e métricas existentes; Cockpit é a autoridade executiva nova.",
  },
  {
    legacyLabel: "Relatórios",
    legacyPath: "/reports",
    hub: "cockpit",
    canonicalLabel: "Relatórios",
    canonicalPath: "/reports",
    roles: generalLegacy,
    note: "Relatórios operacionais existentes preservados dentro do domínio executivo quando o perfil possui o hub.",
  },
  {
    legacyLabel: "Relatórios IA",
    legacyPath: "/reports/ai",
    hub: "cockpit",
    canonicalLabel: "Relatórios com IA",
    canonicalPath: "/reports/ai",
    roles: executives,
    note: "Ferramenta preservada para perfis executivos; não vira hub separado.",
  },

  {
    legacyLabel: "CRM",
    legacyPath: "/crm",
    hub: "customers",
    canonicalLabel: "CRM operacional",
    canonicalPath: "/crm",
    roles: [...generalLegacy, "supervisor", "seller"],
    note: "CRM continua autoridade de leads/clientes; Customer360 é a entrada canônica nova.",
  },
  {
    legacyLabel: "Canais de Venda",
    legacyPath: "/canais-venda",
    hub: "customers",
    canonicalLabel: "Canais de venda",
    canonicalPath: "/canais-venda",
    roles: executives,
    note: "Ferramenta comercial preservada dentro de Clientes.",
  },
  {
    legacyLabel: "Campanhas",
    legacyPath: "/campaigns",
    hub: "customers",
    canonicalLabel: "Campanhas",
    canonicalPath: "/campaigns",
    roles: generalLegacy,
    note: "Aquisição/campanhas permanecem ligadas ao CRM e aos gates de efeito; seller/supervisor não ganham acesso por esta migração.",
  },
  {
    legacyLabel: "E-mails",
    legacyPath: "/emails",
    hub: "customers",
    canonicalLabel: "Campanhas de e-mail",
    canonicalPath: "/emails",
    roles: generalLegacyWithoutAdmin,
    note: "Visibilidade histórica preservada sem ampliar seller/supervisor; envio real continua governado por efeito/provider.",
  },
  {
    legacyLabel: "Prospecção",
    legacyPath: "/prospecting",
    hub: "customers",
    canonicalLabel: "Prospecção",
    canonicalPath: "/prospecting",
    roles: generalLegacy,
    note: "Preservado como ferramenta de aquisição; seller/supervisor não recebem acesso novo.",
  },

  {
    legacyLabel: "Inbox",
    legacyPath: "/inbox",
    hub: "operations",
    canonicalLabel: "Inbox",
    canonicalPath: "/inbox",
    roles: [
      "c_level",
      "moderator",
      "user",
      "sales_manager",
      "franchise_manager",
      "supervisor",
      "seller",
      "client",
    ],
    note: "Fila/conversas preservadas conforme visibilidade histórica; capability/RLS continua autoridade.",
  },
  {
    legacyLabel: "Transferidos",
    legacyPath: "/transfers",
    hub: "operations",
    canonicalLabel: "Transferidos",
    canonicalPath: "/inbox?aba=transferencias",
    roles: [...generalLegacyWithoutAdmin, "client"],
    note: "Compatibilidade do fluxo de handoff sem ampliar acesso a seller/supervisor.",
  },
  {
    legacyLabel: "Agendamentos",
    legacyPath: "/appointments",
    hub: "operations",
    canonicalLabel: "Agendamentos",
    canonicalPath: "/appointments",
    roles: [...generalLegacyWithoutAdmin, "client"],
    note: "Agenda legada preservada; Clinic usa boundary própria quando aplicável.",
  },
  {
    legacyLabel: "Disparos",
    legacyPath: "/blasts",
    hub: "operations",
    canonicalLabel: "Disparos",
    canonicalPath: "/blasts",
    roles: executives,
    note: "Rota operacional preservada para execução governada; não é usada para ampliar o menu histórico de vendedores.",
  },

  {
    legacyLabel: "Marketplace",
    legacyPath: "/marketplace",
    hub: "products",
    canonicalLabel: "Marketplace",
    canonicalPath: "/marketplace",
    roles: ["c_level"],
    note: "Compatibilidade enquanto Product Operating System vira a autoridade do portfólio.",
  },

  {
    legacyLabel: "ERP",
    legacyPath: "/financeiro",
    hub: "finance",
    canonicalLabel: "ERP Financeiro",
    canonicalPath: "/financeiro",
    roles: ["admin", "c_level", "supervisor", "seller"],
    note: "Replica a visibilidade histórica do ERP; Finance V11 permanece autoridade de actuals.",
  },

  // Ajusta EVA, Agentes, Dispositivos e Logs têm um acesso só (Sistema EVA / Comercial), 26/10.
  {
    legacyLabel: "Configurações",
    legacyPath: "/settings",
    hub: "governance",
    canonicalLabel: "Configurações",
    canonicalPath: "/settings",
    roles: generalLegacy,
    note: "Configurações gerais preservadas; perfis especiais seller/supervisor/client não recebem acesso novo.",
  },
  {
    legacyLabel: "Gestão de usuários",
    legacyPath: "/admin/users",
    hub: "governance",
    canonicalLabel: "Gestão de usuários",
    canonicalPath: "/admin/users",
    roles: executives,
    note: "Supabase Auth continua autoridade de identidade; a administração fica sob Governança.",
  },
];

export function getEvaPreservedTools(hub: EvaNavigationHub, role: AppRole | null) {
  if (!role) return [];
  return EVA_PRESERVED_TOOLS.filter(
    (tool) =>
      tool.hub === hub && tool.roles.includes(role) && !isHiddenWorkspaceHref(tool.legacyPath),
  );
}
