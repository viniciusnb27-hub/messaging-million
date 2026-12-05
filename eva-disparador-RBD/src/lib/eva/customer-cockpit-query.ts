// Leitura da carteira em /crm/clientes (VEN-07/VEN-08). Com ~130 mil leads, a
// leitura "250 mais recentes da empresa" fazia o vendedor varrer a empresa
// inteira pela RLS (só os leads dele passam) e estourar o statement timeout.
// O vendedor lê só a própria carteira (índice crm_leads_empresa_assignee_idx);
// quem lê a empresa pagina por cursor (updated_at, id) sem contagem exata.
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { describeRpcError } from "@/lib/eva/conversation-errors";

export const CUSTOMER_COCKPIT_PAGE_SIZE = 100;

const COMPANY_READ_ROLES = ["admin", "c_level", "supervisor", "sales_manager", "franchise_manager"];

export type CustomerCockpitCursor = { updatedAt: string; id: string };

export type CustomerCockpitScope = { ownOnly: true; userId: string } | { ownOnly: false };

export function customerCockpitScope(
  runtime: Pick<EvaV11RuntimeContext, "userId" | "roles" | "capabilities" | "ownerCLevel"> | null,
): CustomerCockpitScope {
  if (!runtime?.userId) return { ownOnly: false };
  const readsCompany =
    runtime.ownerCLevel === true ||
    runtime.capabilities.includes("*") ||
    runtime.roles.some((role) => COMPANY_READ_ROLES.includes(role));
  if (!readsCompany && runtime.roles.includes("seller")) {
    return { ownOnly: true, userId: runtime.userId };
  }
  return { ownOnly: false };
}

// PostgREST `or` filter for the next page of `order by updated_at desc, id desc`.
export function customerCockpitCursorFilter(cursor: CustomerCockpitCursor) {
  const updatedAt = `"${cursor.updatedAt}"`;
  return `updated_at.lt.${updatedAt},and(updated_at.eq.${updatedAt},id.lt.${cursor.id})`;
}

export function nextCustomerCockpitCursor(
  rows: { id: string; updated_at: string }[],
  pageSize = CUSTOMER_COCKPIT_PAGE_SIZE,
): CustomerCockpitCursor | null {
  if (rows.length < pageSize) return null;
  const last = rows[rows.length - 1];
  return last ? { updatedAt: last.updated_at, id: last.id } : null;
}

export function describeCustomerCockpitError(
  error: { message?: string; code?: string } | null | undefined,
) {
  if (
    error?.code === "57014" ||
    /statement timeout|canceling statement/i.test(error?.message ?? "")
  ) {
    return "A carteira demorou demais para carregar. Tente de novo em instantes.";
  }
  if (error?.code === "42501" || /permission denied/i.test(error?.message ?? "")) {
    return "Você não tem acesso a esta carteira.";
  }
  return describeRpcError(error, "Não foi possível carregar os clientes.");
}
