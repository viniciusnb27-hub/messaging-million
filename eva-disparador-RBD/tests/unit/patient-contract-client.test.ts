import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  acceptPatientSalesProposal,
  confirmPatientCancellation,
  fetchPatientCancellationQuote,
  fetchPatientContractTerms,
  PatientContractError,
} from "@/lib/patient-contract-client";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";

const mocks = vi.hoisted(() => ({ data: vi.fn(), auth: vi.fn() }));
vi.mock("@/lib/patient-auth-client", () => ({
  patientDataRequest: (kind: string, name: string, args: unknown) => mocks.data(kind, name, args),
  patientAuthRequest: (path: string, body: unknown) => mocks.auth(path, body),
}));

beforeEach(() => {
  mocks.data.mockReset();
  mocks.auth.mockReset();
});

describe("patient contract client", () => {
  it("reads contracts and resolves null while the RPC is not deployed", async () => {
    mocks.data.mockResolvedValueOnce({ contracts: [{ contractId: "c1" }] });
    expect(await fetchPatientContractTerms()).toEqual([{ contractId: "c1" }]);
    mocks.data.mockRejectedValueOnce(new Error("patient_operation_failed"));
    expect(await fetchPatientContractTerms()).toBeNull();
    mocks.data.mockRejectedValueOnce(new Error("patient_operation_failed"));
    expect(await fetchPatientCancellationQuote("c1")).toBeNull();
  });

  it("keeps refusals as typed errors on reads", async () => {
    mocks.data.mockRejectedValueOnce(new Error("operation_denied"));
    await expect(fetchPatientCancellationQuote("c1")).rejects.toMatchObject({
      name: "PatientContractError",
      code: "operation_denied",
    });
  });

  it("confirms the exact quote and surfaces quote_changed as a code", async () => {
    mocks.auth.mockRejectedValueOnce(new Error("quote_changed"));
    const failure = await confirmPatientCancellation({
      contractId: "c1",
      quoteSha256: "a".repeat(64),
    } as never).catch((error: unknown) => error);
    expect(failure).toBeInstanceOf(PatientContractError);
    expect((failure as PatientContractError).code).toBe("quote_changed");
    expect(mocks.auth).toHaveBeenCalledWith("/plan/cancel", {
      contractId: "c1",
      quoteSha256: "a".repeat(64),
      confirmed: true,
    });
  });

  it("accepts a proposal with the shipped Terms version", async () => {
    mocks.data.mockResolvedValueOnce({ next: "ACCEPT_BILLING" });
    expect((await acceptPatientSalesProposal("p1")).next).toBe("ACCEPT_BILLING");
    expect(mocks.data).toHaveBeenCalledWith("rpc", "eva_patient_sales_proposal_accept", {
      p_proposal_id: "p1",
      p_terms_version_id: PATIENT_TERMS_OF_USE.versionId,
    });
  });
});
