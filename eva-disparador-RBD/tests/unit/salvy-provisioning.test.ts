import { describe, expect, it, vi } from "vitest";
import {
  createSalvyVirtualPhoneAccount,
  evaluateSalvyProvisioningGate,
  listSalvyAvailableAreaCodes,
  reconcileSalvyVirtualPhoneAccount,
  SALVY_AREA_CODES_PATH,
  SALVY_VIRTUAL_PHONE_ACCOUNTS_URL,
} from "../../supabase/functions/_shared/salvyProvisioning";

const request = {
  areaCode: "11",
  name: "EVA operação",
  costCenter: "MobiMedical",
  employeeId: "employee-42",
  customFields: { unit: "online" },
  reconciliationMarker: "f6299984-ea1a-4493-97b9-6778d61ecb4e",
};

describe("Salvy v2 virtual phone provisioning", () => {
  it("reads available area codes from the v2 endpoint", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValue(
        Response.json({ data: [{ areaCode: "11" }, { areaCode: "21", available: false }] }),
      );
    await expect(listSalvyAvailableAreaCodes(fetcher, "server-token")).resolves.toEqual(["11"]);
    expect(fetcher).toHaveBeenCalledWith(
      `${SALVY_VIRTUAL_PHONE_ACCOUNTS_URL}${SALVY_AREA_CODES_PATH}`,
      expect.objectContaining({ method: "GET" }),
    );
  });

  it("posts the documented fields only after the requested area code is available", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json([{ areaCode: "11" }]))
      .mockResolvedValueOnce(Response.json({ id: "salvy-account-1" }, { status: 201 }));
    await expect(createSalvyVirtualPhoneAccount(fetcher, "server-token", request)).resolves.toEqual(
      {
        providerResourceId: "salvy-account-1",
        responseStatus: 201,
      },
    );
    const [url, init] = fetcher.mock.calls[1] as [string, RequestInit];
    expect(url).toBe(SALVY_VIRTUAL_PHONE_ACCOUNTS_URL);
    expect(init.method).toBe("POST");
    expect(JSON.parse(String(init.body))).toEqual({
      areaCode: 11,
      name: "EVA operação",
      costCenter: "MobiMedical",
      employeeId: "employee-42",
      customFields: [
        { label: "unit", type: "text", value: "online" },
        {
          label: "evaProvisioningRequestId",
          type: "text",
          value: request.reconciliationMarker,
        },
      ],
    });
    expect(init.headers).toMatchObject({ Authorization: "Bearer server-token" });
    expect(String(init.body)).not.toContain("server-token");
  });

  it("does not POST when the area code is no longer available", async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json([{ areaCode: "21" }]));
    await expect(
      createSalvyVirtualPhoneAccount(fetcher, "server-token", request),
    ).rejects.toMatchObject({
      code: "salvy_area_code_not_available",
      outcome: "failed",
    });
    expect(fetcher).toHaveBeenCalledOnce();
  });

  it("classifies ambiguous HTTP errors and timeouts as unknown without retrying", async () => {
    const serverError = vi
      .fn()
      .mockResolvedValueOnce(Response.json(["11"]))
      .mockResolvedValueOnce(Response.json({}, { status: 503 }));
    await expect(
      createSalvyVirtualPhoneAccount(serverError, "server-token", request),
    ).rejects.toMatchObject({
      code: "salvy_create_outcome_unknown",
      outcome: "unknown",
    });
    expect(serverError).toHaveBeenCalledTimes(2);

    const timeout = vi
      .fn()
      .mockResolvedValueOnce(Response.json(["11"]))
      .mockRejectedValueOnce(new Error("timeout"));
    await expect(
      createSalvyVirtualPhoneAccount(timeout, "server-token", request),
    ).rejects.toMatchObject({
      code: "salvy_provider_outcome_unknown",
      outcome: "unknown",
    });
    expect(timeout).toHaveBeenCalledTimes(2);
  });

  it("treats a success response without a provider ID as unknown", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json(["11"]))
      .mockResolvedValueOnce(Response.json({ ok: true }));
    await expect(
      createSalvyVirtualPhoneAccount(fetcher, "server-token", request),
    ).rejects.toMatchObject({
      code: "salvy_create_receipt_missing_id",
      outcome: "unknown",
    });
  });

  it("reconciles by its persisted custom field and rejects ambiguous matches", () => {
    expect(
      reconcileSalvyVirtualPhoneAccount(
        [
          {
            id: "salvy-1",
            customFields: [
              { label: "evaProvisioningRequestId", value: request.reconciliationMarker },
            ],
          },
        ],
        request.reconciliationMarker,
      ),
    ).toEqual({ status: "reconciled_created", providerResourceId: "salvy-1" });
    expect(reconcileSalvyVirtualPhoneAccount([], request.reconciliationMarker)).toEqual({
      status: "reconciled_absent",
    });
    expect(() =>
      reconcileSalvyVirtualPhoneAccount(
        [
          {
            id: "salvy-1",
            customFields: [
              { label: "evaProvisioningRequestId", value: request.reconciliationMarker },
            ],
          },
          {
            id: "salvy-2",
            customFields: [
              { label: "evaProvisioningRequestId", value: request.reconciliationMarker },
            ],
          },
        ],
        request.reconciliationMarker,
      ),
    ).toThrow("salvy_reconciliation_ambiguous");
    expect(() =>
      reconcileSalvyVirtualPhoneAccount(
        { data: [], count: 40, next: "next-page" },
        request.reconciliationMarker,
      ),
    ).toThrow("salvy_inventory_incomplete_for_reconciliation");
  });

  it("requires all independent effect gates to be explicitly true", () => {
    expect(evaluateSalvyProvisioningGate({})).toBe(false);
    expect(
      evaluateSalvyProvisioningGate({
        SALVY_PROVISIONING_ENABLED: "true",
        EXTERNAL_EFFECTS: "true",
        EVA_EXTERNAL_EFFECTS: "true",
      }),
    ).toBe(true);
    expect(
      evaluateSalvyProvisioningGate({
        SALVY_PROVISIONING_ENABLED: "true",
        EXTERNAL_EFFECTS: "true",
        EVA_EXTERNAL_EFFECTS: "false",
      }),
    ).toBe(false);
  });
});
