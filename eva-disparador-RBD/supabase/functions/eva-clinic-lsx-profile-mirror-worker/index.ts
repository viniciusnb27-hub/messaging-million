import {
  createServiceClient,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import {
  MOBIMEDICAL_LSX_PROFILE_MIRROR_SCOPE,
  runClinicLsxProfileMirrorTick,
} from "../_shared/clinic-lsx-profile-mirror.ts";

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

// Scheduler-only (verify_jwt=false; the handler requires the scheduler secret, the internal
// secret or the service role). Scope is fixed server-side; no body is read. LSX calls: GET
// filter-patients and PATCH update-patient with only cpf + the divergent name/e-mail/phone.
// The database flag eva.clinic_lsx_phone_mirror (default off) gates the claim; the C-Level
// "Reenviar cadastro para a LSX" button only queues a job that this same worker runs.
Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternalOrServiceRoleRequest(request);
    // Fails before any claim when the server-side LSX token is missing.
    mobmedical.getMedicalApiToken();
    const service = createServiceClient();
    const report = await runClinicLsxProfileMirrorTick(
      {
        service: { rpc: async (name, args) => await service.rpc(name, args) },
        lsxFor: (base) => {
          const cfg = mobmedical.getMedicalConfigFromEnv(base);
          return {
            filterByCpf: (cpf) => mobmedical.filterPatients({ cpf, page: 1, page_size: 50 }, cfg),
            update: (body) =>
              mobmedical.updatePatient(body as mobmedical.UpdatePatientInput, cfg, "PATCH"),
          };
        },
      },
      MOBIMEDICAL_LSX_PROFILE_MIRROR_SCOPE,
    );
    // Counters and codes only: no CPF, name, e-mail, phone or provider id is logged.
    console.log(JSON.stringify({ event: "clinic_lsx_profile_mirror_tick", ...report }));
    return json(200, { ok: true, ...report });
  } catch (error) {
    if (error instanceof HttpError)
      return json(error.status, { ok: false, code: error.code ?? "request_rejected" });
    const code =
      error instanceof Error && /^[a-z0-9_]{1,80}$/.test(error.message)
        ? error.message
        : error instanceof mobmedical.MobMedicalError
          ? "clinic_credentials_missing"
          : "clinic_lsx_profile_mirror_failed";
    console.error(JSON.stringify({ event: "clinic_lsx_profile_mirror_failed", code }));
    return json(500, { ok: false, code });
  }
});
