// Frente H19 / L19: execução manual (interna) da emissão das mensalidades no
// Asaas para uma empresa. O caminho normal é a rotina
// ISSUE_PLAN_GATEWAY_CHARGES no scheduled-jobs-worker; esta função serve para
// a equipe técnica rodar fora do horário (mesmo segredo interno do agendador).
// Corpo: { "organizationId": "<uuid>" }. Resposta sem dado pessoal.

import { errorResponse, jsonResponse, requestId } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { issuePlanGatewayCharges, supabaseFuneralBillingDeps } from "./issue.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (request) => {
  const id = requestId(request);
  try {
    if (request.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);
    const expected = Deno.env.get("INTERNAL_API_HMAC_SECRET");
    if (!expected || request.headers.get("authorization") !== `Bearer ${expected}`) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }
    const body = (await request.json().catch(() => null)) as Record<string, unknown> | null;
    const organizationId = String(body?.organizationId ?? "");
    if (!UUID.test(organizationId)) {
      return jsonResponse({ error: "organizationId inválido." }, 400);
    }
    const encryptionKey = Deno.env.get("DATA_ENCRYPTION_KEY");
    if (!encryptionKey) throw new Error("Chave de criptografia não configurada.");

    const client = serviceClient();
    const summary = await issuePlanGatewayCharges(
      supabaseFuneralBillingDeps(client, encryptionKey),
      organizationId.toLowerCase(),
    );
    return jsonResponse({ ...summary, requestId: id });
  } catch (error) {
    return errorResponse(error, id);
  }
});
