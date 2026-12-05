import { z } from "zod";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { recordGameClientEvent } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const eventSchema = z.object({
  eventName: z.enum(["scene_loaded", "scene_load_failed", "game_fallback_activated", "accessibility_mode_changed", "quality_mode_changed"]),
  sessionId: z.string().uuid().optional(),
  metadata: z.record(z.string().max(80), z.union([z.string().max(160), z.number(), z.boolean()])).refine((value) => Object.keys(value).length <= 12).default({}),
}).strict();

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;
  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) return Response.json({ error: "Gaming não liberado." }, { status: 403 });
  const rate = await checkRateLimit(`gaming:analytics:${session.user.id}:${getClientIp(request)}`, 120, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);
  const parsed = eventSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "Evento inválido." }, { status: 400 });
  await recordGameClientEvent(session, parsed.data.eventName, parsed.data.metadata, parsed.data.sessionId);
  return new Response(null, { status: 204 });
}
