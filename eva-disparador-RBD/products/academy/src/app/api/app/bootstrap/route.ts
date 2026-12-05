import { requireAcademyUser } from "@/lib/auth/central-auth";
import { getAcademyBootstrap } from "@/lib/repositories/academy-repository";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

export async function GET() {
  const session = await requireAcademyUser();
  const data = await getAcademyBootstrap(session);
  return Response.json(data);
}
