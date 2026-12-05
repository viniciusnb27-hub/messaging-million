import {
  createServiceClient,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import { getMedicalApiToken } from "../_shared/mobmedical.ts";
import {
  MOBIMEDICAL_LSX_IMPORT_SCOPE,
  readClinicLsxImportConfig,
  runClinicLsxImportTick,
} from "../_shared/clinic-lsx-patient-import.ts";

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

// Scheduler-only (verify_jwt=false; the handler requires the scheduler secret, the internal
// secret or the service role). Scope is fixed server-side; no body is read. The only LSX call
// is GET filter-patients: this worker never creates or updates a patient in LSX.
// EVA_CLINIC_LSX_IMPORT_ENABLED unset is a no-op; EVA_CLINIC_LSX_IMPORT_MODE defaults to
// dry_run, and apply also needs the database flag eva.clinic_lsx_import.
Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternalOrServiceRoleRequest(request);
    const config = readClinicLsxImportConfig((name) => Deno.env.get(name));
    const service = createServiceClient();
    const report = await runClinicLsxImportTick(
      {
        service: { rpc: async (name, args) => await service.rpc(name, args) },
        fetcher: fetch,
        resolveToken: getMedicalApiToken,
      },
      config,
      MOBIMEDICAL_LSX_IMPORT_SCOPE,
    );
    // Counters and codes only: no CPF, phone, name or provider id is logged.
    console.log(JSON.stringify({ event: "clinic_lsx_import_tick", ...report }));
    return json(200, { ok: true, ...report });
  } catch (error) {
    if (error instanceof HttpError)
      return json(error.status, { ok: false, code: error.code ?? "request_rejected" });
    const code =
      error instanceof Error && /^[a-z0-9_]{1,80}$/.test(error.message)
        ? error.message
        : "clinic_lsx_import_failed";
    console.error(JSON.stringify({ event: "clinic_lsx_import_failed", code }));
    return json(500, { ok: false, code, externalEffects: false });
  }
});
