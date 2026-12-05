import { requireAcademyRootAdmin } from "@/lib/auth/central-auth";
import { getAcademyBootstrap } from "@/lib/repositories/academy-repository";

export const runtime = "nodejs";

export async function GET() {
  const session = await requireAcademyRootAdmin();
  const data = await getAcademyBootstrap(session);
  return Response.json({ data: data.sellers });
}
