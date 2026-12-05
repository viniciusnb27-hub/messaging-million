// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { renderHook, act, waitFor } from "@testing-library/react";
import { createElement, type ReactNode } from "react";
import { describe, expect, it, vi } from "vitest";
const { request } = vi.hoisted(() => ({ request: vi.fn() }));
let currentUser: { id: string } | null = { id: "u1" };
vi.mock("@/lib/patient-auth-client", () => ({ patientDataRequest: request }));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: currentUser }),
}));
import {
  isSafePatientPaymentUrl,
  usePatientPlanCheckout,
  usePatientPlanContext,
} from "@/lib/patient-plan-client";
describe("patient plan client", () => {
  it("accepts only safe Asaas payment URLs", () => {
    expect(isSafePatientPaymentUrl("https://www.asaas.com/c/abc")).toBe(true);
    expect(isSafePatientPaymentUrl("javascript:alert(1)")).toBe(false);
    expect(isSafePatientPaymentUrl("https://evil.example/c")).toBe(false);
    expect(isSafePatientPaymentUrl("https://asaas.com/c/abc#token")).toBe(false);
  });
  it("does not log or expose input fields through the safe URL helper", () => {
    const spy = vi.spyOn(console, "error");
    expect(isSafePatientPaymentUrl("https://www.asaas.com/c/abc?cpf=12345678901")).toBe(true);
    expect(spy).not.toHaveBeenCalled();
    spy.mockRestore();
  });
  it("reuses the same key after UNKNOWN", async () => {
    request
      .mockResolvedValueOnce({ status: "UNKNOWN", paymentUrl: null, benefitActivated: false })
      .mockResolvedValueOnce({ status: "IN_PROGRESS", paymentUrl: null, benefitActivated: false });
    const client = new QueryClient();
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client, children });
    const { result, rerender } = renderHook(() => usePatientPlanCheckout(), { wrapper });
    await act(async () => {
      await result.current.mutateAsync({
        planCode: "INDIVIDUAL",
        dependentCpfs: [],
        dependentPhones: [],
      });
    });
    rerender();
    await act(async () => {
      await result.current.mutateAsync({
        planCode: "INDIVIDUAL",
        dependentCpfs: [],
        dependentPhones: [],
      });
    });
    expect(request.mock.calls[0][2].idempotency_key).toBe(request.mock.calls[1][2].idempotency_key);
  });
  it("fails unsafe CREATED URL and scopes context by user", async () => {
    request.mockResolvedValue({
      status: "CREATED",
      paymentUrl: "https://evil.example/x",
      benefitActivated: false,
    });
    const client = new QueryClient();
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client, children });
    const { result } = renderHook(() => usePatientPlanCheckout(), { wrapper });
    await expect(
      result.current.mutateAsync({
        planCode: "INDIVIDUAL",
        dependentCpfs: [],
        dependentPhones: [],
      }),
    ).rejects.toThrow("Não foi possível preparar");
    currentUser = { id: "u2" };
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? { plans: [], contracts: [], externalEffects: false }
        : {
            role: "holder",
            contractId: null,
            financialStatus: "PENDENTE",
            coverageUntil: null,
            canConsultPaid: false,
            contracts: [],
          },
    );
    const context = renderHook(() => usePatientPlanContext(), { wrapper });
    await waitFor(() => expect(context.result.current.data).toBeTruthy());
    expect(request).toHaveBeenCalledWith("rpc", "eva_patient_plan_self_context", {});
    expect(request).toHaveBeenCalledWith("rpc", "eva_patient_plan_financial_context", {});
  });
  it("accepts a post-paid company life whose contract belongs to the company", async () => {
    currentUser = { id: "u3" };
    const coverageUntil = new Date(Date.now() + 86_400_000).toISOString();
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? { plans: [], contracts: [], externalEffects: false }
        : {
            role: "holder",
            contractId: "company-contract",
            financialStatus: "PAGANTE",
            coverageUntil,
            canConsultPaid: true,
            billingMode: "POSTPAID",
            postpaidLifeId: "life-1",
            contracts: [],
          },
    );
    const client = new QueryClient();
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client, children });
    const context = renderHook(() => usePatientPlanContext(), { wrapper });
    await waitFor(() => expect(context.result.current.data).toBeTruthy());
    expect(context.result.current.data?.financial).toMatchObject({
      status: "PAGANTE",
      postpaid: true,
      paymentUrl: null,
    });
  });
  it("marks the C-Level courtesy as permanent, with no contract or charge", async () => {
    currentUser = { id: "u-clevel" };
    const coverageUntil = new Date(Date.now() + 86_400_000).toISOString();
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? { plans: [], contracts: [], externalEffects: false }
        : {
            role: "holder",
            contractId: null,
            financialStatus: "PAGANTE",
            coverageUntil,
            canConsultPaid: true,
            billingMode: "COURTESY",
            planLabel: "Cortesia",
            clevelCourtesy: true,
            contracts: [],
          },
    );
    const client = new QueryClient();
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client, children });
    const context = renderHook(() => usePatientPlanContext(), { wrapper });
    await waitFor(() => expect(context.result.current.data).toBeTruthy());
    expect(context.result.current.data?.financial).toMatchObject({
      status: "PAGANTE",
      planLabel: "Cortesia",
      permanentCourtesy: true,
      courtesy: null,
      paymentUrl: null,
    });
  });
  it("still refuses a holder whose own declared contract is missing", async () => {
    currentUser = { id: "u4" };
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? { plans: [], contracts: [], externalEffects: false }
        : {
            role: "holder",
            contractId: "missing",
            financialStatus: "PENDENTE",
            coverageUntil: null,
            canConsultPaid: false,
            contracts: [],
          },
    );
    const client = new QueryClient();
    const wrapper = ({ children }: { children: ReactNode }) =>
      createElement(QueryClientProvider, { client, children });
    const context = renderHook(() => usePatientPlanContext(), { wrapper });
    await waitFor(() => expect(context.result.current.error).toBeTruthy());
    expect(context.result.current.error?.message).toBe("financial_context_contract_invalid");
  });
});
