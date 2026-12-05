import { z } from "zod";
import { createGameMissionDraft, listGameMissionVersions } from "@/features/mobimedical/gaming/gaming-admin-repository";
import { getAcademySession } from "@/lib/auth/central-auth";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const createDraftSchema = z.object({ sourceMissionId: z.string().uuid().optional() }).strict();

export async function GET() {
  const session = await getAcademySession();
  if (!session) return Response.json({ error: "Sessão necessária." }, { status: 401 });
  if (!session.access.canAccessAdmin) return Response.json({ error: "Acesso administrativo necessário." }, { status: 403 });
  return Response.json({ versions: await listGameMissionVersions() });
}

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;
  const session = await getAcademySession();
  if (!session) return Response.json({ error: "Sessão necessária." }, { status: 401 });
  if (!session.access.isRootAdmin) return Response.json({ error: "Somente root admin pode criar versões." }, { status: 403 });
  const rate = await checkRateLimit(`gaming:admin:${session.user.id}:${getClientIp(request)}`, 30, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);
  const parsed = createDraftSchema.safeParse(await request.json().catch(() => ({})));
  if (!parsed.success) return Response.json({ error: "Origem de missão inválida." }, { status: 400 });
  try {
    const version = await createGameMissionDraft(session.user.id, parsed.data.sourceMissionId);
    return Response.json({ version }, { status: 201 });
  } catch (error) {
    return Response.json({ error: error instanceof Error ? error.message : "Não foi possível criar o rascunho." }, { status: 400 });
  }
}
