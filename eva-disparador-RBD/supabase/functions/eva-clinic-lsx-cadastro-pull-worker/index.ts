import {
  createServiceClient,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import {
  MOBIMEDICAL_LSX_CADASTRO_SCOPE,
  runClinicLsxCadastroPullTick,
} from "../_shared/clinic-lsx-cadastro-pull.ts";

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

// Scheduler-only (verify_jwt=false; the handler requires the scheduler secret, the internal
// secret or the service role). Scope is fixed server-side; no body is read. The only LSX call is
// GET filter-patients by CPF: this worker never writes to LSX. The database flag
// eva.lsx_cadastro_pos_consulta (default off) gates the claim; jobs are queued when the free
// consultation of a degustação is done.
Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternalOrServiceRoleRequest(request);
    // Fails before any claim when the server-side LSX token is missing.
    mobmedical.getMedicalApiToken();
    const service = createServiceClient();
    const report = await runClinicLsxCadastroPullTick(
      {
        service: { rpc: async (name, args) => await service.rpc(name, args) },
        lsxFor: (base) => {
          const cfg = mobmedical.getMedicalConfigFromEnv(base);
          return {
            filterByCpf: (cpf) => mobmedical.filterPatients({ cpf, page: 1, page_size: 50 }, cfg),
          };
        },
      },
      MOBIMEDICAL_LSX_CADASTRO_SCOPE,
    );
    // Counters, codes and field names only: no CPF, name, e-mail, phone, address or provider id.
    console.log(
      JSON.stringify({
        event: "clinic_lsx_cadastro_pull_tick",
        message: "Leitura do cadastro do paciente na LSX depois da consulta de degustação.",
        ...report,
      }),
    );
    return json(200, { ok: true, ...report });
  } catch (error) {
    if (error instanceof HttpError)
      return json(error.status, { ok: false, code: error.code ?? "request_rejected" });
    const code =
      error instanceof Error && /^[a-z0-9_]{1,80}$/.test(error.message)
        ? error.message
        : error instanceof mobmedical.MobMedicalError
          ? "clinic_credentials_missing"
          : "clinic_lsx_cadastro_pull_failed";
    console.error(
      JSON.stringify({
        event: "clinic_lsx_cadastro_pull_failed",
        message:
          "Não consegui ler na LSX o cadastro dos pacientes que terminaram a consulta de degustação.",
        code,
      }),
    );
    return json(500, { ok: false, code });
  }
});
