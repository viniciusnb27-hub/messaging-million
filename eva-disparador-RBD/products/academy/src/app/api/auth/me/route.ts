import { NextResponse } from "next/server";
import { getAcademySession } from "@/lib/auth/central-auth";

export const dynamic = "force-dynamic";

export async function GET() {
  const session = await getAcademySession();
  if (!session) {
    return NextResponse.json({ error: "Sessao invalida ou expirada." }, { status: 401 });
  }
  return NextResponse.json({
    user: session.user,
    access: session.access,
    expiresAt: session.expiresAt,
  });
}

