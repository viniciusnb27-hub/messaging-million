import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { createOrResumeGameSession } from "@/features/mobimedical/gaming/gaming-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const createSessionSchema = z.object({
  missionId: z.string().trim().min(1).max(80),
  mode: z.enum(["campaign", "duty", "arena", "laboratory", "league"]).default("campaign"),
  difficulty: z.enum(["guided", "consultant"]).default("guided"),
  localCheckpoint: z.object({
    discoveredClueIds: z.array(z.string().trim().min(1).max(80)).max(30),
    selectedActionIds: z.array(z.string().trim().min(1).max(80)).max(80),
  }).strict().optional(),
}).strict();

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) {
    return Response.json({ error: "Gaming não está liberado para este usuário." }, { status: 403 });
  }
  const rate = await checkRateLimit(`gaming:start:${session.user.id}:${getClientIp(request)}`, 12, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const parsed = createSessionSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "Informe uma missão válida." }, { status: 400 });
  try {
    const gameSession = await createOrResumeGameSession(
      session,
      parsed.data.missionId,
      parsed.data.mode,
      parsed.data.difficulty,
      parsed.data.localCheckpoint
    );
    return Response.json({ session: gameSession }, { status: 201 });
  } catch (error) {
    return Response.json({ error: error instanceof Error ? error.message : "Não foi possível iniciar a missão." }, { status: 400 });
  }
}
