import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { completeModuleForSession } from "@/lib/repositories/academy-repository";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const paramsSchema = z.object({
  moduleId: z.string().min(1),
});

export async function POST(request: Request, context: { params: Promise<{ moduleId: string }> }) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const params = paramsSchema.safeParse(await context.params);
  if (!params.success) return Response.json({ error: params.error.flatten() }, { status: 400 });

  try {
    const result = await completeModuleForSession(session, params.data.moduleId);
    return Response.json(result);
  } catch (error) {
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel concluir o modulo." },
      { status: 400 }
    );
  }
}
