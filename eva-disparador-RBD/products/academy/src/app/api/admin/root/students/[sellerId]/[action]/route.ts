import { z } from "zod";
import { requireAcademyRootAdmin } from "@/lib/auth/central-auth";
import { runRootStudentAction } from "@/lib/repositories/academy-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const payloadSchema = z.object({
  reason: z.string().optional(),
  limit: z.coerce.number().min(0).max(999).optional(),
  certified: z.boolean().optional(),
  approvedReason: z.string().optional(),
}).passthrough();

export async function POST(
  request: Request,
  { params }: { params: Promise<{ sellerId: string; action: string }> }
) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyRootAdmin();
  const rate = await checkRateLimit(`root-action:${session.user.id}:${getClientIp(request)}`, 60, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const { sellerId, action } = await params;
  const body = await request.json().catch(() => ({}));
  const parsed = payloadSchema.safeParse(body);
  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  if (action === "reset-score" && (!parsed.data.reason || parsed.data.reason.trim().length < 8)) {
    return Response.json({ error: "Informe uma justificativa de pelo menos 8 caracteres para resetar o score." }, { status: 400 });
  }

  await runRootStudentAction(session.user.id, sellerId, action, parsed.data);
  return Response.json({ ok: true });
}
