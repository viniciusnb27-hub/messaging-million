import { NextResponse } from "next/server";
import { z } from "zod";
import { academyRoleToCentralGrant, centralAdminFetch, centralUserInputSchema, requireAcademyAdmin } from "@/lib/auth/central-auth";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const dynamic = "force-dynamic";

export async function PATCH(request: Request, context: { params: Promise<{ id: string }> }) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyAdmin();
  if (!session.access.canManageUsers) {
    return NextResponse.json({ error: "Seu perfil nao pode alterar usuarios." }, { status: 403 });
  }

  const { id } = await context.params;
  const body: unknown = await request.json().catch(() => ({}));
  const parsed = centralUserInputSchema.partial().safeParse(body);
  if (!parsed.success) {
    return NextResponse.json({ error: z.treeifyError(parsed.error) }, { status: 400 });
  }

  const role = parsed.data.role;
  const data = await centralAdminFetch<unknown>(`/api/users/${encodeURIComponent(id)}`, session.token, {
    method: "PATCH",
    body: JSON.stringify({
      ...parsed.data,
      ...(role ? { role: role === "seller" ? "operator" : role, products: [academyRoleToCentralGrant(role)] } : {}),
    }),
  });
  return NextResponse.json(data);
}
