import { useQuery } from "@tanstack/react-query";
import { env } from "./env";
import { resolveOrganizationId } from "./payment-settings";
import { supabase } from "./supabase";

/**
 * Permissões do usuário logado na empresa (códigos como finance.write e
 * admin.full), lidas pelas políticas de leitura de organization_memberships,
 * membership_roles, roles, role_permissions e permissions.
 *
 * Serve só para mostrar ou esconder botões. Quem decide é o banco: cada
 * comando confere a permissão de novo.
 */

export interface MyAccess {
  organizationId: string;
  permissions: ReadonlySet<string>;
}

type Row = Record<string, unknown>;

function rows(value: unknown): Row[] {
  if (Array.isArray(value)) {
    return value.filter((item): item is Row => item !== null && typeof item === "object");
  }
  return value !== null && typeof value === "object" ? [value as Row] : [];
}

/** Extrai os códigos do retorno aninhado (memberships > roles > permissions). */
export function permissionCodesFrom(value: unknown): Set<string> {
  const codes = new Set<string>();
  for (const membership of rows(value)) {
    for (const link of rows(membership.membership_roles)) {
      for (const role of rows(link.roles)) {
        for (const grant of rows(role.role_permissions)) {
          for (const permission of rows(grant.permissions)) {
            if (typeof permission.code === "string") codes.add(permission.code);
          }
        }
      }
    }
  }
  return codes;
}

export async function loadMyAccess(tenantSlug: string, userId: string): Promise<MyAccess> {
  const organizationId = await resolveOrganizationId(tenantSlug);
  const response = (await supabase
    .from("organization_memberships")
    .select("id, membership_roles(roles(role_permissions(permissions(code))))")
    .eq("organization_id", organizationId)
    .eq("profile_id", userId)
    .eq("status", "ACTIVE")) as { data: unknown; error: unknown };
  if (response.error) return { organizationId, permissions: new Set() };
  return { organizationId, permissions: permissionCodesFrom(response.data) };
}

/** Empresa e permissões de quem está logado (só com o banco conectado). */
export function useMyAccess(tenantSlug: string, userId: string | null | undefined) {
  return useQuery({
    queryKey: ["my-access", tenantSlug, userId ?? ""],
    queryFn: () => loadMyAccess(tenantSlug, userId ?? ""),
    enabled: !env.useMocks && Boolean(userId),
    staleTime: 5 * 60_000,
  });
}
