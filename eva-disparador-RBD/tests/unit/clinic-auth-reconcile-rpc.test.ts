import { beforeEach, describe, expect, it, vi } from "vitest";

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc } }));
import { confirmAuthReconcile, previewAuthReconcile } from "@/lib/eva/clinic-auth-reconcile";

const company = "00000000-0000-4000-8000-000000000001";
const patient = "00000000-0000-4000-8000-000000000002";
const client = "00000000-0000-4000-8000-000000000003";
const preview = {
  empresaId: company,
  userId: patient,
  displayName: "Pessoa sintética",
  cpfMasked: "***.***.***-25",
  phoneMasked: "***4321",
  fingerprint: "a".repeat(64),
  candidates: [
    {
      clientId: client,
      name: "Cliente sintético",
      phoneMasked: "***4321",
      status: "active",
      blocked: false,
    },
  ],
  externalEffects: false,
};
const input = {
  empresaId: company,
  userId: patient,
  clientId: client,
  expectedFingerprint: preview.fingerprint,
  reason: "Verificação documental da mesma pessoa",
  idempotencyKey: "00000000-0000-4000-8000-000000000004",
};
const receipt = {
  status: "COMPLETED",
  userId: patient,
  clientId: client,
  authLinkId: "00000000-0000-4000-8000-000000000005",
  commandId: "00000000-0000-4000-8000-000000000006",
  externalEffects: false,
};

beforeEach(() => {
  rpc.mockReset();
});
describe("clinic reconciliation RPC boundary", () => {
  it("sends exact normalized CPF and validates a masked bounded preview", async () => {
    rpc.mockResolvedValue({ data: preview, error: null });
    expect(await previewAuthReconcile(company, "529.982.247-25")).toEqual(preview);
    expect(rpc).toHaveBeenCalledWith("eva_clinic_auth_reconcile_preview", {
      p_empresa_id: company,
      p_cpf: "52998224725",
    });
  });
  it.each([
    { empresaId: "wrong-company" },
    { fingerprint: "not-a-digest" },
    { externalEffects: true },
    { cpfMasked: "52998224725" },
    { phoneMasked: "11987654321" },
    { candidates: null },
    { candidates: [null] },
    { candidates: [...preview.candidates, ...preview.candidates] },
  ])("rejects malformed or unmasked preview %j", async (change) => {
    rpc.mockResolvedValue({ data: { ...preview, ...change }, error: null });
    await expect(previewAuthReconcile(company, "52998224725")).rejects.toThrow(
      "preview_unavailable",
    );
  });
  it("does not surface raw structured RPC errors", async () => {
    rpc.mockResolvedValue({ data: null, error: { message: "sensitive backend details" } });
    await expect(previewAuthReconcile(company, "52998224725")).rejects.toThrow(
      "preview_unavailable",
    );
  });
  it("does not surface transport exceptions", async () => {
    rpc.mockRejectedValue(new Error("sensitive transport details"));
    await expect(confirmAuthReconcile(input)).rejects.toThrow("clinic_reconcile_request_failed");
  });
  it("requires an exact auditable receipt", async () => {
    rpc.mockResolvedValue({ data: receipt, error: null });
    expect(await confirmAuthReconcile(input)).toEqual(receipt);
    expect(rpc).toHaveBeenCalledWith("eva_clinic_auth_reconcile_confirm", {
      p_empresa_id: company,
      p_user_id: patient,
      p_client_id: client,
      p_expected_fingerprint: preview.fingerprint,
      p_reason: input.reason,
      p_idempotency_key: input.idempotencyKey,
    });
  });
  it.each([
    { userId: client },
    { clientId: patient },
    { status: "PENDING" },
    { externalEffects: true },
    { commandId: "" },
    { authLinkId: "not-a-uuid" },
  ])("rejects an inconsistent receipt %j", async (change) => {
    rpc.mockResolvedValue({ data: { ...receipt, ...change }, error: null });
    await expect(confirmAuthReconcile(input)).rejects.toThrow("reconcile_unavailable");
  });
});
