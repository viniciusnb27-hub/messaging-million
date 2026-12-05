import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  HttpError,
  jsonResponse,
  logEvent,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";
import {
  createGoogleAdsProvider,
  GoogleAdsError,
  loadCredentials,
  toSpendIngestRows,
} from "../_shared/providers/google-ads.ts";
import { ADS_CREDENTIAL_NAMES, adsEnv } from "../_shared/ads-credentials.ts";

// Scheduler-only (x-eva-internal-secret). Com as flags eva.google_ads_sync e eva.google_ads_controls
// desligadas (padrão) não lê nem muda nada. O Google Ads é fonte de dados: lê campanhas e cliques,
// entrega o gasto ao ROI (#809, eva_ads_spend_ingest, se existir e estiver ligado) e aplica os
// pedidos de mudança que a Diretoria confirmou (um por empresa por chamada).
serve(async (request) => {
  try {
    requirePost(request);
    await requireInternalRequest(request);
    const service = createServiceClient();
    const { data: targets, error } = await service.rpc("eva_google_ads_sync_targets");
    if (error) throw new HttpError(503, "google_ads_targets_unavailable", "Indisponível.");
    const list = Array.isArray(targets) ? targets : [];
    if (list.length === 0) return jsonResponse(request, 200, { ok: true, empresas: 0 });

    const results: Record<string, unknown>[] = [];

    for (const target of list) {
      const empresaId = String(target.empresa_id);
      const customerId = String(target.customer_id);
      const daysBack = Number(target.days_back) || 3;
      const outcome: Record<string, unknown> = { empresa_id: empresaId };
      // Credenciais: as salvas em Integrações → Anúncios para a empresa; senão as env vars.
      let provider: ReturnType<typeof createGoogleAdsProvider>;
      try {
        const { env } = await adsEnv({ empresaId, names: ADS_CREDENTIAL_NAMES.google_ads });
        provider = createGoogleAdsProvider(loadCredentials(env));
      } catch (cause) {
        outcome.sync_error =
          cause instanceof GoogleAdsError ? cause.code : "google_ads_secrets_missing";
        results.push(outcome);
        continue;
      }
      try {
        const [rows, clicks] = await Promise.all([
          provider.readCampaigns(customerId, daysBack),
          provider.readClicks(customerId, daysBack),
        ]);
        const { data, error: ingestError } = await service.rpc("eva_google_ads_ingest", {
          p_empresa_id: empresaId,
          p_customer_id: customerId,
          p_rows: rows,
          p_clicks: clicks,
        });
        if (ingestError) throw new GoogleAdsError("google_ads_ingest_failed", 503);
        outcome.ingested = data;
        // ROI: a função só existe depois do #809; sem ela (ou com a flag do ROI OFF) o gasto fica
        // apenas aqui, sem erro.
        const spend = await service.rpc("eva_ads_spend_ingest", {
          p_empresa_id: empresaId,
          p_source: "google_api",
          p_rows: toSpendIngestRows(rows),
        });
        outcome.roi = spend.error ? "unavailable" : (spend.data?.reason ?? "ingested");
      } catch (cause) {
        outcome.sync_error =
          cause instanceof GoogleAdsError ? cause.code : "google_ads_sync_failed";
      }

      if (target.controls_enabled === true) {
        const { data: claim } = await service.rpc("eva_google_ads_change_claim", {
          p_empresa_id: empresaId,
        });
        if (claim && !claim.skipped) {
          try {
            await provider.applyChange(customerId, claim);
            await service.rpc("eva_google_ads_change_finish", {
              p_request_id: claim.id,
              p_ok: true,
            });
            outcome.change = { id: claim.id, status: "applied" };
          } catch (cause) {
            const code = cause instanceof GoogleAdsError ? cause.code : "google_ads_change_failed";
            await service.rpc("eva_google_ads_change_finish", {
              p_request_id: claim.id,
              p_ok: false,
              p_code: code,
            });
            outcome.change = { id: claim.id, status: "failed", code };
          }
        } else if (claim?.skipped) {
          outcome.change = { id: claim.id, status: "failed", code: claim.code };
        }
      }
      results.push(outcome);
    }
    logEvent("google_ads_sync", { empresas: results.length });
    return jsonResponse(request, 200, { ok: true, empresas: results.length, results });
  } catch (error) {
    if (error instanceof GoogleAdsError)
      return jsonResponse(request, error.status, { ok: false, code: error.code });
    return errorResponse(request, error);
  }
});
