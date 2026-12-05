import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { saveCrmRecordForSession } from "@/lib/repositories/academy-repository";
import { validateCrm } from "@/lib/rules/scoring";
import { validateRequestOrigin } from "@/lib/security/request-guard";
import type { CrmRecord } from "@/lib/types";
import { crmRecordSchema } from "@/lib/validators/domain";

export const runtime = "nodejs";

const schema = z.object({
  leadId: z.string().uuid(),
  record: crmRecordSchema,
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const body = await request.json();
  const parsed = schema.safeParse(body);
  if (!parsed.success) return Response.json({ error: parsed.error.flatten() }, { status: 400 });

  const record = parsed.data.record as CrmRecord;
  const validation = validateCrm(record);
  try {
    await saveCrmRecordForSession(session, parsed.data.leadId, record, validation.completed);
  } catch (error) {
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel salvar o CRM." },
      { status: 403 }
    );
  }
  return Response.json({ ok: true, completed: validation.completed, missing: validation.missing });
}
