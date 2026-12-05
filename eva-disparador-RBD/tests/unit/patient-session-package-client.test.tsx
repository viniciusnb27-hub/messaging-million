// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, renderHook } from "@testing-library/react";
import type { ReactNode } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  usePatientSessionPackageBuy,
  usePatientSessionSlotsConfirm,
} from "@/lib/patient-session-package-client";

const request = vi.hoisted(() => vi.fn());
const clinic = vi.hoisted(() => ({
  recheck: vi.fn(),
  CheckError: class extends Error {
    constructor(readonly status: "UNKNOWN" | "NOT_CONFIRMED") {
      super(status);
    }
  },
}));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  recheckClientAppointment: clinic.recheck,
  ClinicAppointmentCheckError: clinic.CheckError,
}));
vi.mock("@/lib/patient-auth-client", () => ({ patientDataRequest: request }));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "user" } }),
}));
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: () => true,
  safePatientPix: () => null,
}));

const wrapper = ({ children }: { children: ReactNode }) => (
  <QueryClientProvider client={new QueryClient()}>{children}</QueryClientProvider>
);
const slot = (date: string) => ({
  beneficiaryClientId: "b1",
  specialty: "8",
  date,
  time: "10:00",
  doctor: null,
});
const input = {
  sessions: 2,
  totalCents: 9980,
  specialtyName: "Psicologia",
  slots: [slot("2026-11-10"), slot("2026-11-17")],
};
const created = {
  status: "CREATED",
  packageId: "p1",
  totalCents: 19960,
  paymentUrl: null,
  benefitActivated: false,
};
const keys = () =>
  request.mock.calls.map(([, , body]) => (body as { idempotency_key: string }).idempotency_key);

describe("compra do pacote: chave de idempotência", () => {
  beforeEach(() => request.mockReset());

  it("depois da resposta, o próximo pacote igual é outra compra", async () => {
    request.mockResolvedValue(created);
    const { result } = renderHook(() => usePatientSessionPackageBuy(), { wrapper });
    await act(() => result.current.mutateAsync(input));
    await act(() => result.current.mutateAsync(input));
    expect(keys()[0]).not.toBe(keys()[1]);
  });

  it("erro de rede repete a mesma chave", async () => {
    request.mockRejectedValueOnce(new Error("network")).mockResolvedValue(created);
    const { result } = renderHook(() => usePatientSessionPackageBuy(), { wrapper });
    await act(() => result.current.mutateAsync(input).catch(() => undefined));
    await act(() => result.current.mutateAsync(input));
    expect(keys()[0]).toBe(keys()[1]);
  });

  it("erro de rede com outro horário é outra compra, com outra chave", async () => {
    request.mockRejectedValueOnce(new Error("network")).mockResolvedValue(created);
    const { result } = renderHook(() => usePatientSessionPackageBuy(), { wrapper });
    await act(() => result.current.mutateAsync(input).catch(() => undefined));
    await act(() =>
      result.current.mutateAsync({ ...input, slots: [slot("2026-11-11"), slot("2026-11-17")] }),
    );
    expect(keys()[0]).not.toBe(keys()[1]);
  });

  it("manda especialidade e horários para a Edge", async () => {
    request.mockResolvedValue(created);
    const { result } = renderHook(() => usePatientSessionPackageBuy(), { wrapper });
    await act(() => result.current.mutateAsync(input));
    expect(request.mock.calls[0][2]).toMatchObject({
      session_package_sessions: 2,
      session_package_specialty: "Psicologia",
      session_package_slots: input.slots,
      expected_total_cents: 9980,
    });
  });

  it("recusa do banco é definitiva: a próxima tentativa usa outra chave", async () => {
    request
      .mockRejectedValueOnce(new Error("patient_session_package_pending"))
      .mockResolvedValue(created);
    const { result } = renderHook(() => usePatientSessionPackageBuy(), { wrapper });
    await act(() => result.current.mutateAsync(input).catch(() => undefined));
    await act(() => result.current.mutateAsync(input));
    expect(keys()[0]).not.toBe(keys()[1]);
  });
});

describe("confirmação depois do pagamento", () => {
  beforeEach(() => {
    request.mockReset();
    clinic.recheck.mockReset();
  });

  it("horário que saiu não para os outros e fica como perdido", async () => {
    request.mockResolvedValue({ requestId: "r", status: "AWAITING_PROVIDER_RECHECK" });
    clinic.recheck
      .mockResolvedValueOnce({ ok: true, status: "CONFIRMED" })
      .mockRejectedValueOnce(new clinic.CheckError("NOT_CONFIRMED"))
      .mockRejectedValueOnce(new clinic.CheckError("UNKNOWN"));
    const { result } = renderHook(() => usePatientSessionSlotsConfirm(), { wrapper });
    let outcome;
    await act(async () => {
      outcome = await result.current.mutateAsync(["s1", "s2", "s3"]);
    });
    expect(outcome).toEqual({ confirmed: 1, lost: 1, waiting: 1 });
    expect(request).toHaveBeenCalledWith("rpc", "eva_clinic_session_slot_request", {
      p_slot_id: "s1",
    });
    expect(clinic.recheck).toHaveBeenCalledWith("r", true);
  });
});
