import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  addPatientPostpaidLife,
  fetchPatientPostpaidLives,
  removePatientPostpaidLife,
} from "@/lib/patient-postpaid-lives-client";
import { readFileSync } from "node:fs";

const mocks = vi.hoisted(() => ({ data: vi.fn() }));
vi.mock("@/lib/patient-auth-client", () => ({
  patientDataRequest: (kind: string, name: string, args: unknown) => mocks.data(kind, name, args),
  patientAuthRequest: vi.fn(),
}));

beforeEach(() => {
  mocks.data.mockReset();
});

describe("patient post-paid lives client", () => {
  it("reads the roster and resolves null while the RPC is not deployed", async () => {
    mocks.data.mockResolvedValueOnce({ contractId: "c1", lives: [] });
    expect(await fetchPatientPostpaidLives("c1")).toEqual({ contractId: "c1", lives: [] });
    expect(mocks.data).toHaveBeenCalledWith("rpc", "eva_patient_postpaid_lives", {
      p_contract_id: "c1",
    });
    mocks.data.mockRejectedValueOnce(new Error("patient_operation_failed"));
    expect(await fetchPatientPostpaidLives("c1")).toBeNull();
    mocks.data.mockRejectedValueOnce(new Error("operation_denied"));
    await expect(fetchPatientPostpaidLives("c1")).rejects.toMatchObject({
      name: "PatientContractError",
      code: "operation_denied",
    });
  });

  it("adds and removes lives through their RPCs and keeps failures typed", async () => {
    mocks.data.mockResolvedValueOnce({ contractId: "c1", livesUsed: 1 });
    await addPatientPostpaidLife("c1", "111.444.777-35", "41992345678");
    expect(mocks.data).toHaveBeenCalledWith("rpc", "eva_patient_postpaid_life_add", {
      p_contract_id: "c1",
      p_cpf: "111.444.777-35",
      p_phone: "41992345678",
    });
    mocks.data.mockResolvedValueOnce({ contractId: "c1", livesUsed: 0 });
    await removePatientPostpaidLife("c1", "l1");
    expect(mocks.data).toHaveBeenCalledWith("rpc", "eva_patient_postpaid_life_remove", {
      p_contract_id: "c1",
      p_life_id: "l1",
    });
    mocks.data.mockRejectedValueOnce(new Error("patient_operation_failed"));
    await expect(addPatientPostpaidLife("c1", "1", "1")).rejects.toMatchObject({
      code: "patient_operation_failed",
    });
    mocks.data.mockRejectedValueOnce(new Error("patient_dependent_phone_required"));
    await expect(addPatientPostpaidLife("c1", "111.444.777-35", "")).rejects.toMatchObject({
      code: "patient_dependent_phone_required",
    });
  });

  it("is allowed by the patient BFF proxy", () => {
    const server = readFileSync("src/lib/patient-auth-server.ts", "utf8");
    for (const name of [
      "eva_patient_postpaid_lives",
      "eva_patient_postpaid_life_add",
      "eva_patient_postpaid_life_remove",
    ])
      expect(server).toContain(`"${name}",`);
  });
});
