import { runGatewayChargeSync } from "../_shared/payments/gateway-charge-sync.ts";
import {
  createServiceClient,
  errorResponse,
  jsonResponse,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";

// Worker de sincronização de cobranças, para provedor sem webhook documentado. Sem JWT: só o
// agendador interno, pelo segredo interno. Nenhum agendador chama esta função por enquanto. Sem
// conexão ligada não faz nada; com conexão, o banco só libera cobranças com o provedor ligado e as
// flags eva.gateway_charge_sync e eva.gateway_event_processing da empresa.
Deno.serve(async (request) => {
  try {
    requirePost(request);
    await requireInternalRequest(request);
    return jsonResponse(request, 200, await runGatewayChargeSync(createServiceClient()));
  } catch (error) {
    return errorResponse(request, error);
  }
});
