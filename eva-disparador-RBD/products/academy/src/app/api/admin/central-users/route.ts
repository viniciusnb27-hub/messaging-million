import { NextResponse } from "next/server";
import { z } from "zod";
import { academyRoleToCentralGrant, centralAdminFetch, centralUserInputSchema, requireAcademyAdmin } from "@/lib/auth/central-auth";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const dynamic = "force-dynamic";

export async function GET() {
  const session = await requireAcademyAdmin();
  const data = await centralAdminFetch<unknown>("/api/users", session.token);
  return NextResponse.json(data);
}

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyAdmin();
  if (!session.access.canManageUsers) {
    return NextResponse.json({ error: "Seu perfil nao pode criar usuarios." }, { status: 403 });
  }

  const body: unknown = await request.json().catch(() => ({}));
  const parsed = centralUserInputSchema.required({ password: true }).safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: z.treeifyError(parsed.error) }, { status: 400 });
  }

  const { role, ...user } = parsed.data;
  const data = await centralAdminFetch<unknown>("/api/users", session.token, {
    method: "POST",
    body: JSON.stringify({
      ...user,
      role: role === "seller" ? "operator" : role === "root_admin" ? "admin" : role,
      products: [academyRoleToCentralGrant(role)],
    }),
  });
  return NextResponse.json(data, { status: 201 });
}
