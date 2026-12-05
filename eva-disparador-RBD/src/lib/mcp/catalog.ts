export type EvaMcpToolCatalogItem = {
  name: string;
  title: string;
  access: "read";
  source: "bussola" | "finance" | "academy" | "connectivity";
  description: string;
};

/**
 * The browser-facing control plane only displays this catalog. Invocation still
 * happens through the authenticated MCP transport and never from the UI.
 */
export const EVA_MCP_TOOL_CATALOG: readonly EvaMcpToolCatalogItem[] = [
  {
    name: "echo",
    title: "Conectividade",
    access: "read",
    source: "connectivity",
    description: "Confirma que o transporte MCP autenticado respondeu.",
  },
  {
    name: "bussola_read",
    title: "Consultar a Bússola",
    access: "read",
    source: "bussola",
    description: "Lê registros vigentes, dentro do nível de quem autenticou.",
  },
  {
    name: "finance_summary",
    title: "Inteligência financeira",
    access: "read",
    source: "finance",
    description: "Lê cenário financeiro sem lançamento, payout ou liquidação.",
  },
  {
    name: "academy_snapshot",
    title: "Progresso da Academy",
    access: "read",
    source: "academy",
    description: "Lê cursos, módulos, progresso e certificações.",
  },
] as const;
