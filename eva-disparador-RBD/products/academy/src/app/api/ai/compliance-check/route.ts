import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { detectComplianceRisks } from "@/lib/rules/scoring";
import { validateRequestOrigin } from "@/lib/security/request-guard";

const requestSchema = z.object({
  text: z.string().max(8_000).default(""),
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  await requireAcademyUser();
  const body = await request.json();
  const parsed = requestSchema.safeParse(body);

  if (!parsed.success) {
    return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  }

  return Response.json({
    findings: detectComplianceRisks(parsed.data.text),
  });
}
