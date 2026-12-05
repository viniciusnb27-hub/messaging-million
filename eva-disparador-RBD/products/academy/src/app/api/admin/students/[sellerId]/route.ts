import { z } from "zod";
import { requireAcademyAdmin } from "@/lib/auth/central-auth";
import { getAdminStudentDetail } from "@/lib/repositories/academy-repository";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

const paramsSchema = z.object({ sellerId: z.string().uuid() });

export async function GET(
  _request: Request,
  context: { params: Promise<{ sellerId: string }> }
) {
  await requireAcademyAdmin();
  const parsed = paramsSchema.safeParse(await context.params);
  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });

  const detail = await getAdminStudentDetail(parsed.data.sellerId);
  if (!detail) return Response.json({ error: "Aluno nao encontrado." }, { status: 404 });
  return Response.json({ data: detail });
}
