import { z } from "zod";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { updateGamePreferences } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const preferenceSchema = z.object({
  preferredMode: z.enum(["guided", "consultant", "essential"]).optional(),
  qualityPreference: z.enum(["auto", "high", "balanced", "economy"]).optional(),
  leaderboardOptIn: z.boolean().optional(),
}).strict().refine((value) => Object.keys(value).length > 0, "Informe ao menos uma preferência.");

export async function PATCH(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;
  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) {
    return Response.json({ error: "Gaming não está liberado para este usuário." }, { status: 403 });
  }
  const rate = await checkRateLimit(`gaming:preferences:${session.user.id}:${getClientIp(request)}`, 30, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);
  const parsed = preferenceSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "Preferências inválidas." }, { status: 400 });
  await updateGamePreferences(session, parsed.data);
  return Response.json({ ok: true });
}
