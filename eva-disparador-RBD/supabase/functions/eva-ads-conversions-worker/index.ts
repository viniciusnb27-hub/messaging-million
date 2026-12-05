import {
  createServiceClient,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import { configFromEnv, ENV, runAdsConversionsTick } from "../_shared/ads-conversions.ts";
import { adsEnv } from "../_shared/ads-credentials.ts";

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

// Scheduler-only (verify_jwt=false; the handler requires the scheduler secret, the internal
// secret or the service role). No body is read. Calls: Meta Graph /{pixel}/events and Google Ads
// customers/{id}:uploadClickConversions (plus the OAuth token refresh), each only when all of its
// env values exist. The database flag eva.ads_conversions (default off) gates the queue; phone and
// e-mail arrive already SHA-256 hashed from the claim.
Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternalOrServiceRoleRequest(request);
    // A fila atende todas as empresas: vale a credencial salva em Integrações → Anúncios quando
    // uma única empresa a salvou; senão (ou sem nenhuma salva) a env var.
    const { env } = await adsEnv({ empresaId: null, names: Object.values(ENV) });
    const config = configFromEnv(env);
    const service = createServiceClient();
    const report = await runAdsConversionsTick({
      service: { rpc: async (name, args) => await service.rpc(name, args) },
      fetch: async (url, init) =>
        await fetch(url, { ...init, signal: AbortSignal.timeout(15_000) }),
      config,
    });
    // Counters and codes only: no hash, click id, token or lead id is logged.
    console.log(JSON.stringify({ event: "ads_conversions_tick", ...report }));
    return json(200, { ok: true, ...report });
  } catch (error) {
    if (error instanceof HttpError)
      return json(error.status, { ok: false, code: error.code ?? "request_rejected" });
    const code =
      error instanceof Error && /^[a-z0-9_]{1,80}$/.test(error.message)
        ? error.message
        : "ads_conversions_failed";
    console.error(JSON.stringify({ event: "ads_conversions_failed", code }));
    return json(500, { ok: false, code });
  }
});
