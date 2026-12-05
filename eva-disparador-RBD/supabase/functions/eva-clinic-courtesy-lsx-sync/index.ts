import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  requirePost,
  requireUser,
} from "../_shared/request-security.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import {
  MOBIMEDICAL_COURTESY_LSX_SCOPE,
  runClinicCourtesyLsxTick,
  sha256Hex,
} from "../_shared/clinic-courtesy-lsx.ts";
import { readClinicFinancialSyncConfig } from "../_shared/clinic-financial-sync-config.ts";
import { processClinicFinancialSyncBatch } from "../_shared/clinic-financial-sync-worker.ts";
import { createClinicSuspensionReviewStore } from "../_shared/clinic-suspension-review-store.ts";

// "Cortesia: ativar/desativar" (20261026200100). The Diretoria screen calls this right after
// public.eva_clinic_courtesy_set so LSX follows at once instead of on the next worker round.
// verify_jwt=true; the caller must be the Diretoria (eva_clinic_courtesy_list answers
// allowed=true only to an active C-Level with org.manage). No body is read and the scope is
// fixed server-side. LSX is written only behind the same gates as the financial sync
// (EVA_CLINIC_FINANCIAL_SYNC_ENABLED, EVA_CLINIC_REAL_EFFECTS, the scoped authorization and
// EVA_CLINIC_SUSPENSION_MODE); with them off the jobs wait for the periodic worker.
Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const { data: access, error: accessError } = await createUserClient(request).rpc(
      "eva_clinic_courtesy_list",
      { p_empresa: MOBIMEDICAL_COURTESY_LSX_SCOPE.empresaId, p_client_ids: [] },
    );
    if (accessError || (access as { allowed?: unknown } | null)?.allowed !== true)
      throw new HttpError(403, "clinic_courtesy_access_denied", "Somente a Diretoria.");

    const config = readClinicFinancialSyncConfig(
      (name) => Deno.env.get(name),
      MOBIMEDICAL_COURTESY_LSX_SCOPE,
    );
    if (!config.enabled)
      return jsonResponse(request, 200, {
        ok: true,
        lsxEnabled: false,
        code: config.error ?? "clinic_financial_sync_off",
      });

    const service = createServiceClient();
    const rpc = {
      rpc: async (name: string, args?: Record<string, unknown>) => await service.rpc(name, args),
    };
    const courtesy = await runClinicCourtesyLsxTick(
      {
        service: rpc,
        sha256Hex,
        lsxFor: (base) => {
          const cfg = mobmedical.getMedicalConfigFromEnv(base);
          return {
            page: (page) => mobmedical.filterPatients({ page, page_size: 50 }, cfg),
            filterByCpf: (cpf) => mobmedical.filterPatients({ cpf, page: 1, page_size: 50 }, cfg),
            update: (body) =>
              mobmedical.updatePatient(body as mobmedical.UpdatePatientInput, cfg, "PATCH"),
            toggle: (body) => mobmedical.togglePatientStatus(body, cfg),
          };
        },
      },
      { ...MOBIMEDICAL_COURTESY_LSX_SCOPE, suspension: config.suspension },
    );
    // Patients already stamped in LSX follow the existing reconciliation, run now too.
    const financialSync = await processClinicFinancialSyncBatch(
      {
        service: rpc,
        resolveConfig: async (record) => mobmedical.getMedicalConfigFromEnv(record.providerBaseUrl),
        suspensionReviews: createClinicSuspensionReviewStore(service),
      },
      { ...MOBIMEDICAL_COURTESY_LSX_SCOPE, suspension: config.suspension },
    );
    // Counters and codes only: no CPF, name or provider id is logged or returned.
    console.log(JSON.stringify({ event: "clinic_courtesy_lsx_sync", ...courtesy }));
    return jsonResponse(request, 200, {
      ok: true,
      lsxEnabled: true,
      courtesy,
      financialSync: {
        claimed: financialSync.claimed,
        verified: financialSync.verified,
        unknown: financialSync.unknown,
      },
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
