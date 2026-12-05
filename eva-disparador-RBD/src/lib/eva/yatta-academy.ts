import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { getEvaPortfolioProduct } from "@/lib/eva/product-portfolio";

// Academy, produto da EVA (codigo ACADEMY, schema academy): progresso por
// vendedor e trilha (RPC eva_academy_team_progress) e, enquanto as telas de aula
// ainda rodam no app academy.yattatecnologia.com, a ponte de login unico (edge
// academy-sso-handoff, desligada ate o dono ligar).

/** Flag do módulo Academy separado (app próprio, login único pela EVA). Desligada por padrão. */
export const ACADEMY_MODULO_FLAG = "eva.academy_modulo";

export const YATTA_ACADEMY_SSO_ACTION = "https://academy.yattatecnologia.com/auth/sso";

export type YattaAcademyProgressRow = {
  seller_user_id: string;
  seller_name: string | null;
  trilha: string;
  enrolled: boolean;
  modules_total: number;
  modules_completed: number;
  lessons_completed: number;
  last_activity_at: string | null;
  score_total: number | null;
  current_level: number | null;
  approved: boolean | null;
  certified_at: string | null;
};

export type YattaAcademySeller = {
  userId: string;
  name: string;
  enrolled: boolean;
  approved: boolean;
  score: number | null;
  level: number | null;
  lastActivityAt: string | null;
  trilhas: Array<{ trilha: string; completed: number; total: number }>;
};

/** Trilha = codigo de public.eva_products (GERAL quando o modulo nao tem produto). */
export function yattaAcademyTrilhaLabel(trilha: string): string {
  if (trilha === "GERAL") return "Geral";
  return getEvaPortfolioProduct(trilha)?.name ?? trilha;
}

/** One entry per seller, trilhas in the order the RPC returns them. */
export function groupYattaAcademyProgress(
  rows: readonly YattaAcademyProgressRow[],
): YattaAcademySeller[] {
  const sellers = new Map<string, YattaAcademySeller>();
  for (const row of rows) {
    let seller = sellers.get(row.seller_user_id);
    if (!seller) {
      seller = {
        userId: row.seller_user_id,
        name: row.seller_name?.trim() || "Sem nome",
        enrolled: row.enrolled,
        approved: row.approved === true,
        score: row.score_total,
        level: row.current_level,
        lastActivityAt: null,
        trilhas: [],
      };
      sellers.set(row.seller_user_id, seller);
    }
    if (
      row.last_activity_at &&
      (!seller.lastActivityAt || row.last_activity_at > seller.lastActivityAt)
    ) {
      seller.lastActivityAt = row.last_activity_at;
    }
    if (row.modules_total > 0) {
      seller.trilhas.push({
        trilha: row.trilha,
        completed: row.modules_completed,
        total: row.modules_total,
      });
    }
  }
  return [...sellers.values()];
}

export function useYattaAcademyProgress(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: ["yatta-academy-progress", empresaId],
    enabled: Boolean(empresaId),
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_academy_team_progress", {
        p_empresa_id: empresaId ?? null,
      });
      if (error) throw new Error(error.message || "yatta_academy_progress_failed");
      return groupYattaAcademyProgress(
        Array.isArray(data) ? (data as YattaAcademyProgressRow[]) : [],
      );
    },
  });
}

/**
 * Asks the Edge Function for a 60-second assertion and posts it to the fixed
 * Academy endpoint. The assertion goes in the form body, never in the URL.
 */
/** O 503 `academy_sso_disabled` vem na mensagem ou no corpo da resposta da função. */
async function academySsoDisabled(error: unknown): Promise<boolean> {
  const e = error as { message?: string; context?: { json?: () => Promise<unknown> } };
  if (e?.message?.includes(ACADEMY_SSO_DISABLED)) return true;
  try {
    const body = (await e?.context?.json?.()) as { code?: string; error?: string } | undefined;
    return body?.code === ACADEMY_SSO_DISABLED || body?.error === ACADEMY_SSO_DISABLED;
  } catch {
    return false;
  }
}

export async function openYattaAcademy(empresaId?: string | null, doc: Document = document) {
  const { data, error } = await supabase.functions.invoke("academy-sso-handoff", {
    body: empresaId ? { empresaId } : {},
  });
  const payload = (data ?? null) as { action?: unknown; assertion?: unknown } | null;
  if (error && (await academySsoDisabled(error))) throw new Error(ACADEMY_SSO_DISABLED);
  if (
    error ||
    payload?.action !== YATTA_ACADEMY_SSO_ACTION ||
    typeof payload.assertion !== "string" ||
    !payload.assertion
  ) {
    throw new Error("yatta_academy_sso_unavailable");
  }
  const form = doc.createElement("form");
  form.method = "POST";
  form.action = YATTA_ACADEMY_SSO_ACTION;
  form.style.display = "none";
  const input = doc.createElement("input");
  input.type = "hidden";
  input.name = "assertion";
  input.value = payload.assertion;
  form.appendChild(input);
  doc.body.appendChild(form);
  form.submit();
}

// ── Quem vê o quê no painel ───────────────────────────────────────────────────────────────────

/** Papel ativo vendedor: só a própria linha, sem a equipe. */
export function academyRowsForViewer(
  sellers: readonly YattaAcademySeller[],
  viewer: { userId?: string | null; vendedor?: boolean },
): YattaAcademySeller[] {
  if (!viewer.vendedor) return [...sellers];
  return sellers.filter((seller) => seller.userId === viewer.userId);
}

/** "Você" só na linha da própria pessoa; as outras mostram o nome (ou o nome do perfil de reserva). */
export function academySellerLabel(
  seller: Pick<YattaAcademySeller, "userId" | "name">,
  viewer: { userId?: string | null; profileName?: string | null },
): string {
  if (viewer.userId && seller.userId === viewer.userId) return "Você";
  if (seller.name && seller.name !== "Sem nome") return seller.name;
  return viewer.profileName?.trim() || seller.name || "Sem nome";
}

export const ACADEMY_SSO_DISABLED = "academy_sso_disabled";

/** Vendedor: texto simples. Supervisor/Diretoria: a causa técnica no servidor. */
export function academyOpenErrorMessage(code: string | null, vendedor: boolean): string {
  if (code === ACADEMY_SSO_DISABLED && !vendedor) {
    return "Entrada no Academy desligada no servidor (ACADEMY_SSO_ENABLED).";
  }
  return "O Academy ainda não está liberado para entrar pela EVA. Fale com o gestor.";
}
