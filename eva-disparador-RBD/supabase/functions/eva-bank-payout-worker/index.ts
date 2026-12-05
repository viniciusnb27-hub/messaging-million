import { runBankPayoutWorker } from "../_shared/payments/bank-payout-worker.ts";
import {
  HttpError,
  createServiceClient,
  requireInternalRequest,
} from "../_shared/request-security.ts";

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

// Só o agendador interno chama (x-eva-internal-secret); não aceita corpo nem escopo do chamador.
// Quem decide o que roda é a flag eva.bank_payouts de cada empresa, conferida no banco. Nenhum
// agendador chama esta função ainda.
Deno.serve(async (request) => {
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  try {
    await requireInternalRequest(request);
  } catch (error) {
    if (error instanceof HttpError) return json(error.status, { error: error.code });
    return json(503, { error: "internal_authentication_unavailable" });
  }
  try {
    return json(200, await runBankPayoutWorker(createServiceClient()));
  } catch {
    return json(503, { error: "bank_payout_worker_unavailable" });
  }
});
