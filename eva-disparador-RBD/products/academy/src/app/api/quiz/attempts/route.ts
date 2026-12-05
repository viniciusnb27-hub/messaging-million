import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { saveQuizAttemptForSession } from "@/lib/repositories/academy-repository";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const schema = z.object({
  answers: z.record(z.string(), z.string()),
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const body = await request.json();
  const parsed = schema.safeParse(body);
  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });

  const result = await saveQuizAttemptForSession(session, parsed.data.answers);
  return Response.json(result);
}
