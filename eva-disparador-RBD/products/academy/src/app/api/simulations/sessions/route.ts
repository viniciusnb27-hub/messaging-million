import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import {
  createSimulationSession,
  listSimulationSessionsForSession,
} from "@/lib/repositories/academy-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const simulationIdSchema = z.string().trim().min(1).max(80);
const createSessionSchema = z.object({ simulationId: simulationIdSchema }).strict();

export async function GET(request: Request) {
  const session = await requireAcademyUser();
  const parsed = simulationIdSchema.safeParse(new URL(request.url).searchParams.get("simulationId"));
  if (!parsed.success) {
    return Response.json({ error: "Informe uma simulacao valida." }, { status: 400 });
  }

  const sessions = await listSimulationSessionsForSession(session, parsed.data);
  return Response.json({ sessions });
}

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const rate = await checkRateLimit(`simulation:create:${session.user.id}:${getClientIp(request)}`, 20, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const parsed = createSessionSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) {
    return Response.json({ error: "Informe uma simulacao valida." }, { status: 400 });
  }

  try {
    const created = await createSimulationSession(session, parsed.data.simulationId);
    if (!created) return Response.json({ error: "Nao foi possivel iniciar a simulacao." }, { status: 503 });
    return Response.json({ session: created }, { status: 201 });
  } catch (error) {
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel iniciar a simulacao." },
      { status: 400 }
    );
  }
}
