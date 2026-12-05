import { z } from "zod";
import { getAcademySession } from "@/lib/auth/central-auth";
import { query } from "@/lib/db/client";
import { getLeadAccess } from "@/lib/rules/scoring";
import { getSellerById } from "@/lib/repositories/academy-repository";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const requestSchema = z.object({
  sellerId: z.string().uuid(),
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await getAcademySession();
  if (!session) return Response.json({ error: "Sessao obrigatoria." }, { status: 401 });
  if (!session.access.isRootAdmin) return Response.json({ error: "Acesso root admin obrigatorio." }, { status: 403 });

  const body = await request.json();
  const parsed = requestSchema.safeParse(body);

  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });

  const seller = await getSellerById(parsed.data.sellerId);
  if (!seller) return Response.json({ error: "Vendedor nao encontrado." }, { status: 404 });

  const access = getLeadAccess(seller);
  const dailyLimit = typeof access.dailyLimit === "number" ? access.dailyLimit : 99;

  await query(
    `UPDATE sellers
     SET current_level = $2, daily_lead_limit = $3
     WHERE id = $1`,
    [seller.id, access.level.id, dailyLimit]
  );

  return Response.json({ seller: { ...seller, currentLevel: access.level.id, dailyLeadLimit: dailyLimit }, access });
}
