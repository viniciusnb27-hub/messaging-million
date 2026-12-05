import { leadAssignSchema } from "@/lib/validators/domain";
import { requireAcademyAdmin } from "@/lib/auth/central-auth";
import { getSellerById } from "@/lib/repositories/academy-repository";
import { isSellerApproved } from "@/lib/rules/scoring";
import { query } from "@/lib/db/client";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  await requireAcademyAdmin();
  const body = await request.json();
  const parsed = leadAssignSchema.safeParse(body);

  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });

  const lead = await query<{ source: string }>(
    "SELECT source FROM leads WHERE id = $1 LIMIT 1",
    [parsed.data.leadId]
  );
  if (!lead.rows[0]) {
    return Response.json({ error: "Lead nao encontrado." }, { status: 404 });
  }

  const leadSource = lead.rows[0].source ?? "";
  const isFromEvaSource = leadSource.toLocaleLowerCase().includes("eva");
  if (isFromEvaSource) {
    const seller = await getSellerById(parsed.data.sellerId);
    if (!seller) return Response.json({ error: "Vendedor nao encontrado." }, { status: 404 });
    if (!isSellerApproved(seller)) {
      return Response.json(
        { error: "Vendedor nao aprovado para recebimento de leads do EVA.", code: "seller_not_approved" },
        { status: 403 }
      );
    }
  }

  const result = await query<{ id: string }>(
    `UPDATE leads
     SET assigned_to = $2, assigned_at = now(), status = CASE WHEN status = 'novo' THEN 'em atendimento' ELSE status END
     WHERE id = $1
     RETURNING id`,
    [parsed.data.leadId, parsed.data.sellerId]
  );

  return Response.json({ assigned: Boolean(result.rows[0]), leadId: result.rows[0]?.id ?? null });
}
