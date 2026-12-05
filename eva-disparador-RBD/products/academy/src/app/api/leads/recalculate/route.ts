import { leadService } from "@/lib/services/lead-service";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { validateRequestOrigin } from "@/lib/security/request-guard";
import { leadClassifySchema } from "@/lib/validators/domain";

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  await requireAcademyUser();
  const body = await request.json();
  const parsed = leadClassifySchema.safeParse(body);

  if (!parsed.success) {
    return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  }

  return Response.json(leadService.classify(parsed.data));
}
