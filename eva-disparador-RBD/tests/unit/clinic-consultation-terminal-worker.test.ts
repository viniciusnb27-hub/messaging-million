import { beforeEach, describe, expect, it, vi } from "vitest";
const history = vi.hoisted(() => vi.fn());
vi.mock("../../supabase/functions/_shared/clinic-consultation-history.ts", () => ({
  lookupConsultationHistory: history,
}));
import { processClinicConsultationTerminals } from "../../supabase/functions/_shared/clinic-consultation-terminal-worker.ts";
const scope = {
  empresaId: "11111111-1111-4111-8111-111111111111",
  productId: "22222222-2222-4222-8222-222222222222",
};
const candidate = {
  ...scope,
  attemptId: "33333333-3333-4333-8333-333333333333",
  clientId: "44444444-4444-4444-8444-444444444444",
  consultationCode: "POOL_UNIT_1",
  cpf: "52998224725",
  createdAt: "2026-10-07T12:00:00Z",
  providerBaseUrl: "https://portal.mobimedical.com.br",
};
const receipt = {
  status: "FINISHED",
  clinicalCompleted: true,
  endedAt: "2026-10-07T12:30:00Z",
  receiptHash: "a".repeat(64),
  doctorCpfSha256: "b".repeat(64),
  doctorCrmSha256: "c".repeat(64),
};
function fixture(rows: unknown[] = [candidate]) {
  const rpc = vi
    .fn()
    .mockResolvedValueOnce({ data: { records: rows }, error: null })
    .mockResolvedValue({
      data: { status: "FINISHED", clinicalCompleted: true, externalEffects: false },
      error: null,
    });
  const resolveConfig = vi
    .fn()
    .mockResolvedValue({ base: candidate.providerBaseUrl, token: "unit_private_token" });
  return { rpc, resolveConfig, deps: { service: { rpc }, resolveConfig } };
}
describe("authenticated provider consultation terminal consumer", () => {
  beforeEach(() => {
    history.mockReset();
    history.mockResolvedValue(receipt);
  });
  it("stores only verified provider completion and doctor hashes, not browser return values", async () => {
    const f = fixture();
    const result = await processClinicConsultationTerminals(f.deps, scope);
    expect(result).toEqual({
      checked: 1,
      finished: 1,
      canceled: 0,
      open: 0,
      unknown: 0,
      externalEffects: false,
    });
    expect(f.rpc).toHaveBeenLastCalledWith("eva_clinic_consultation_terminal_record", {
      p_attempt_id: candidate.attemptId,
      p_code: candidate.consultationCode,
      p_status: "FINISHED",
      p_ended_at: receipt.endedAt,
      p_receipt_hash: receipt.receiptHash,
      p_doctor_cpf_hash: receipt.doctorCpfSha256,
      p_doctor_crm_hash: receipt.doctorCrmSha256,
    });
    expect(JSON.stringify(result)).not.toContain(candidate.cpf);
  });
  it("denies a foreign tenant before credentials or provider calls", async () => {
    const f = fixture([{ ...candidate, empresaId: "55555555-5555-4555-8555-555555555555" }]);
    await expect(processClinicConsultationTerminals(f.deps, scope)).rejects.toThrow(
      "candidates_invalid",
    );
    expect(f.resolveConfig).not.toHaveBeenCalled();
    expect(history).not.toHaveBeenCalled();
  });
  it("never declares a canceled appointment as a physician consultation", async () => {
    history.mockResolvedValue({
      status: "CANCELED",
      clinicalCompleted: false,
      endedAt: null,
      receiptHash: receipt.receiptHash,
    });
    const f = fixture();
    f.rpc.mockResolvedValue({
      data: { status: "CANCELED", clinicalCompleted: false, externalEffects: false },
      error: null,
    });
    const result = await processClinicConsultationTerminals(f.deps, scope);
    expect(result.finished).toBe(0);
    expect(result.canceled).toBe(1);
    expect(f.rpc.mock.calls[1][1]).toMatchObject({
      p_ended_at: null,
      p_doctor_cpf_hash: null,
      p_doctor_crm_hash: null,
    });
  });
  it("does not commit an open/not found encounter", async () => {
    history.mockResolvedValue({ status: "OPEN" });
    const f = fixture();
    expect(await processClinicConsultationTerminals(f.deps, scope)).toMatchObject({
      open: 1,
      finished: 0,
    });
    expect(f.rpc).toHaveBeenCalledTimes(1);
  });
  it("does not report missing or malformed database acknowledgment as medical completion", async () => {
    const f = fixture();
    f.rpc.mockResolvedValue({ data: {}, error: null });
    expect(await processClinicConsultationTerminals(f.deps, scope)).toMatchObject({
      unknown: 1,
      finished: 0,
    });
  });
  it("does not write a terminal receipt after unverified provider history", async () => {
    history.mockRejectedValue(new Error("clinic_history_ambiguous"));
    const f = fixture();
    expect(await processClinicConsultationTerminals(f.deps, scope)).toMatchObject({
      unknown: 1,
      finished: 0,
    });
    expect(f.rpc).toHaveBeenCalledTimes(1);
  });
});
