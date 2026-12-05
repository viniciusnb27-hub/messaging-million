import {
  HttpError,
  createServiceClient,
  requireInternalRequest,
} from "../_shared/request-security.ts";
import { runLeadProfileWorker } from "../_shared/lead-live-profile-worker.ts";
import { getPlatformLlmKey } from "../_shared/platformLlm.ts";

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

// Só o agendador interno chama (x-eva-internal-secret). Sem corpo. Perfil vivo do lead (F4b):
// o banco só entrega mensagens com a flag eva.lead_live_profile_ai ligada para a empresa; sem a
// flag a fila vem vazia e nenhuma chamada de IA acontece. Modelo econômico primeiro; a escalação
// (LEAD_PROFILE_ESCALATION_MODEL, padrão gpt-6.1-terra) só entra quando a resposta vem inválida
// ou incerta. Não envia mensagem a ninguém.
Deno.serve(async (request) => {
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  try {
    await requireInternalRequest(request);
  } catch (error) {
    if (error instanceof HttpError) return json(error.status, { error: error.code });
    return json(503, { error: "internal_authentication_unavailable" });
  }
  try {
    const key = getPlatformLlmKey();
    const escalation = Deno.env.get("LEAD_PROFILE_ESCALATION_MODEL")?.trim() || "gpt-6.1-terra";
    const receipt = await runLeadProfileWorker(
      createServiceClient(),
      key ? { apiKey: key, escalationModel: escalation } : null,
    );
    return json(200, receipt);
  } catch {
    return json(503, { error: "lead_profile_worker_unavailable" });
  }
});
