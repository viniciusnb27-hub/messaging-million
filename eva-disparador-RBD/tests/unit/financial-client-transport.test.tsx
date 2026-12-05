import { cleanup, renderHook, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";

const request = vi.fn();
let financial: any;

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient-a" } }),
}));
vi.mock("@/lib/patient-auth-client", () => ({
  patientDataRequest: (...args: any[]) => request(...args),
}));

import { usePatientPlanContext } from "@/lib/patient-plan-client";

function wrapper({ children }: { children: ReactNode }) {
  return (
    <QueryClientProvider
      client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
    >
      {children}
    </QueryClientProvider>
  );
}

function selfContext() {
  return { plans: [], contracts: [], externalEffects: false };
}
function financialContext(overrides: Record<string, unknown> = {}) {
  return {
    role: "holder",
    contractId: "contract-current",
    financialStatus: "PAGANTE",
    coverageUntil: "2099-12-31T00:00:00.000Z",
    canConsultPaid: true,
    contracts: [
      {
        contractId: "contract-current",
        planCode: "INDIVIDUAL",
        status: "ACTIVE",
        financialStatus: "PAGANTE",
        amountCents: 3990,
        coverageUntil: "2099-12-31T00:00:00.000Z",
        nextDueDate: null,
        paymentUrl: null,
        dependentSlots: [],
      },
    ],
    ...overrides,
  };
}
function renderContext() {
  return renderHook(() => usePatientPlanContext(), { wrapper });
}

afterEach(() => {
  cleanup();
  request.mockReset();
});

describe("patient plan financial transport", () => {
  it("parses a dependent with top-level holder contract without inventing dependent payment", async () => {
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? selfContext()
        : financialContext({ role: "dependent", contracts: [], paymentUrl: "https://bad.invalid" }),
    );
    const result = renderContext();
    await waitFor(() => expect(result.result.current.isSuccess).toBe(true));
    expect(result.result.current.data?.financial).toMatchObject({
      role: "dependent",
      contractId: "contract-current",
      paymentUrl: null,
    });
  });

  it("rejects a holder whose declared contract is absent", async () => {
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? selfContext()
        : financialContext({
            contracts: [{ ...financialContext().contracts[0], contractId: "other" }],
          }),
    );
    const result = renderContext();
    await waitFor(() => expect(result.result.current.isError).toBe(true));
  });

  it("selects only the exact declared contract instead of the first row", async () => {
    const current = financialContext().contracts[0];
    request.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_plan_self_context"
        ? selfContext()
        : financialContext({
            contracts: [{ ...current, contractId: "unrelated", amountCents: 9990 }, current],
          }),
    );
    const result = renderContext();
    await waitFor(() => expect(result.result.current.isSuccess).toBe(true));
    expect(result.result.current.data?.financial?.amountCents).toBe(3990);
    expect(result.result.current.data?.financial?.contractId).toBe("contract-current");
  });

  it("rejects false paid entitlement and invalid status", async () => {
    for (const override of [{ canConsultPaid: false }, { financialStatus: "INVALID" }]) {
      request.mockImplementation(async (_kind: string, name: string) =>
        name === "eva_patient_plan_self_context" ? selfContext() : financialContext(override),
      );
      const result = renderContext();
      await waitFor(() => expect(result.result.current.isError).toBe(true));
      cleanup();
      request.mockReset();
    }
  });
});
