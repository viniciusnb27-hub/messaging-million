import "server-only";

import { isAcademyDatabaseConfigured, query } from "@/lib/db/client";
import { type EvaRole } from "@/lib/auth/eva-sso";

export type AcademyProfileRole = "seller" | "manager" | "admin";
export type EvaProfileResult = { profileId: string | null; sellerId: string | null; role: AcademyProfileRole };

const profileRoles: readonly string[] = ["seller", "manager", "admin"];

/**
 * Primeiro acesso e reconferencia: academy.eva_ensure_profile (F3) cria/atualiza perfil e vendedor.
 * Idempotente. O papel devolvido vem do banco da EVA (user_roles), nunca do claim do cookie.
 * 42501 = colaborador sem acesso (inativo, sem empresa ativa ou so-cliente).
 */
export async function ensureEvaProfile(user: { id: string; email: string; name: string; role: EvaRole }): Promise<EvaProfileResult> {
  // Sem banco (dev local): nenhum privilegio elevado.
  if (!isAcademyDatabaseConfigured()) return { profileId: null, sellerId: null, role: "seller" };
  const result = await query<{ eva_ensure_profile: { profile_id?: string; seller_id?: string; role?: string } | null }>(
    "SELECT academy.eva_ensure_profile($1, $2, $3, $4) AS eva_ensure_profile",
    [user.id, user.email, user.name, user.role]
  );
  const row = result.rows[0]?.eva_ensure_profile;
  if (!row || typeof row.role !== "string" || !profileRoles.includes(row.role)) {
    throw new Error("Resposta invalida de academy.eva_ensure_profile.");
  }
  return { profileId: row.profile_id ?? null, sellerId: row.seller_id ?? null, role: row.role as AcademyProfileRole };
}
