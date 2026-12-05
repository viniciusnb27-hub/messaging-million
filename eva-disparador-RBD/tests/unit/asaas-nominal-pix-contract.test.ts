import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const root = process.cwd();
const source = await readFile(
  resolve(root, "supabase/functions/asaas-nominal-pix/index.ts"),
  "utf8",
);
const migration = await readFile(
  resolve(root, "supabase/migrations/20260906040000_eva_asaas_nominal_pix_test_command.sql"),
  "utf8",
);

describe("asaas nominal PIX test command", () => {
  it("keeps the effect C-Level-only, explicit and fixed to the safe nominal amount", () => {
    expect(source).toContain('action: z.literal("create_nominal_pix")');
    expect(source).toContain("acknowledge_external_effect: z.literal(true)");
    expect(source).toContain("const NOMINAL_AMOUNT_CENTS = 500");
    expect(source).toContain('rpc("eva_service_is_c_level_owner"');
    expect(source).not.toContain('schema("private")');
    expect(source).toContain("p_amount_cents: NOMINAL_AMOUNT_CENTS");
  });

  it("keeps PII transient and the provider key server-only", () => {
    expect(source).toContain("await asaasRuntimeToken(service)");
    expect(source).not.toContain("console.log");
    expect(source).toContain("customerFingerprint");
    expect(source).toContain('name: "HMAC", hash: "SHA-256"');
    expect(migration).toContain("cpf_fingerprint text not null");
    expect(migration).not.toContain("customer_name");
    expect(migration).not.toContain("mobile_phone");
    expect(migration).toContain(
      "revoke all on table private.eva_asaas_nominal_pix_requests from public, anon, authenticated, service_role",
    );
  });

  it("reserves and finalizes the provider effect idempotently without granting access", () => {
    expect(migration).toContain("unique (actor_user_id, idempotency_key)");
    expect(migration).toContain("unique (empresa_id, actor_user_id, due_date)");
    expect(migration).toContain("for update");
    expect(migration).toContain("v_request.status = 'UNKNOWN'");
    expect(migration).toContain("status = 'UNKNOWN' and p_status = 'CREATED'");
    expect(source).toContain("nominal_pix_outcome_unknown");
    expect(source).toContain("/payments?externalReference=");
    expect(source).toContain("/pixQrCode");
    expect(source).not.toContain("eva_clinic_entitlements");
    expect(source).not.toContain("send-message");
    expect(source).toContain('rpc("eva_finance_my_access"');
  });
});
