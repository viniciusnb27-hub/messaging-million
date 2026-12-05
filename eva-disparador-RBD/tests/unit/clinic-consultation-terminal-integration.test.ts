import { afterEach, describe, expect, it, vi } from "vitest";
import { processClinicConsultationTerminals } from "../../supabase/functions/_shared/clinic-consultation-terminal-worker";
import { lookupConsultationHistory } from "../../supabase/functions/_shared/clinic-consultation-history";

const empresaId = "11111111-1111-4111-8111-111111111111";
const productId = "22222222-2222-4222-8222-222222222222";
const cpf = "52998224725";
const doctorCpf = "52998224725";
const base = { base: "https://portal.mobimedical.com.br/", token: "synthetic-provider-token" };
const now = new Date("2026-10-07T22:00:00.000Z");

function service(records: unknown[]) {
  const rpc = vi.fn(async (name: string) => {
    if (name === "eva_clinic_consultation_terminal_candidates")
      return { data: { records }, error: null };
    return {
      data: { status: "FINISHED", clinicalCompleted: true, externalEffects: false },
      error: null,
    };
  });
  return { rpc };
}
function candidate(attemptId: string, code: string) {
  return {
    attemptId,
    consultationCode: code,
    createdAt: "2026-10-07T16:00:00.000Z",
    empresaId,
    productId,
    clientId: "33333333-3333-4333-8333-333333333333",
    cpf,
    providerBaseUrl: base.base,
  };
}
function provider(row: unknown) {
  return vi.fn(
    async () =>
      new Response(JSON.stringify({ count: 1, next: null, previous: null, results: [row] }), {
        status: 200,
      }),
  );
}

afterEach(() => vi.useRealTimers());

describe("clinic consultation terminal integration", () => {
  it("uses actual history helper and records a finished consultation with default worker clock", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(now);
    const candidateRow = candidate("44444444-4444-4444-8444-444444444444", "FIN-1");
    const fetcher = provider({
      code: "FIN-1",
      type: "POOL",
      meeting_status: "FINISHED",
      start_at: "2026-10-07T17:00:00-03:00",
      end_at: "2026-10-07T17:30:00-03:00",
      patient: { name: "Paciente", cpf },
      doctor: { name: "Dra", cpf: doctorCpf, crm: "CRM-1" },
    });
    const svc = service([candidateRow]);
    await expect(
      lookupConsultationHistory(fetcher, base, {
        cpf,
        consultationCode: "FIN-1",
        attemptCreatedAt: candidateRow.createdAt,
      }),
    ).resolves.toMatchObject({ status: "FINISHED" });
    const result = await processClinicConsultationTerminals(
      { service: svc, fetcher, resolveConfig: async () => base },
      { empresaId, productId },
    );
    expect(result).toMatchObject({ checked: 1, finished: 1, unknown: 0, externalEffects: false });
    expect(svc.rpc).toHaveBeenCalledWith(
      "eva_clinic_consultation_terminal_record",
      expect.objectContaining({ p_status: "FINISHED" }),
    );
  });

  it("records canceled consultation without doctor hashes or clinical completion", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(now);
    const candidateRow = candidate("55555555-5555-4555-8555-555555555555", "CAN-1");
    const fetcher = provider({
      code: "CAN-1",
      type: "POOL",
      meeting_status: "CANCELED",
      start_at: null,
      end_at: null,
      patient: { name: "Paciente", cpf },
      doctor: null,
    });
    const svc = service([candidateRow]);
    svc.rpc.mockImplementation(async (name: string, input?: any) =>
      name === "eva_clinic_consultation_terminal_candidates"
        ? { data: { records: [candidateRow] }, error: null }
        : {
            data: { status: "CANCELED", clinicalCompleted: false, externalEffects: false },
            error: null,
          },
    );
    const result = await processClinicConsultationTerminals(
      { service: svc, fetcher, resolveConfig: async () => base },
      { empresaId, productId },
    );
    expect(result).toMatchObject({ canceled: 1, finished: 0, unknown: 0 });
    expect(svc.rpc).toHaveBeenCalledWith(
      "eva_clinic_consultation_terminal_record",
      expect.objectContaining({
        p_status: "CANCELED",
        p_ended_at: null,
        p_doctor_cpf_hash: null,
        p_doctor_crm_hash: null,
      }),
    );
  });
});
