import { requireAcademyRootAdmin } from "@/lib/auth/central-auth";
import { getAcademyBootstrap } from "@/lib/repositories/academy-repository";

export const runtime = "nodejs";

export async function GET(
  _request: Request,
  { params }: { params: Promise<{ sellerId: string }> }
) {
  const session = await requireAcademyRootAdmin();
  const { sellerId } = await params;
  const data = await getAcademyBootstrap(session);
  const seller = data.sellers.find((item) => item.id === sellerId || item.centralUserId === sellerId);
  if (!seller) return Response.json({ error: "Aluno nao encontrado." }, { status: 404 });
  return Response.json({ data: seller });
}
