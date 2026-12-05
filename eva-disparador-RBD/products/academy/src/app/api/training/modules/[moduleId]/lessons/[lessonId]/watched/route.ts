import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { markLessonWatchedForSession } from "@/lib/repositories/academy-repository";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const paramsSchema = z.object({
  moduleId: z.string().trim().min(1).max(100),
  lessonId: z.string().trim().min(1).max(100),
});

export async function POST(
  request: Request,
  context: { params: Promise<{ moduleId: string; lessonId: string }> }
) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const parsed = paramsSchema.safeParse(await context.params);
  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });

  try {
    const result = await markLessonWatchedForSession(session, parsed.data.moduleId, parsed.data.lessonId);
    return Response.json(result);
  } catch (error) {
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel registrar a aula assistida." },
      { status: 400 }
    );
  }
}
