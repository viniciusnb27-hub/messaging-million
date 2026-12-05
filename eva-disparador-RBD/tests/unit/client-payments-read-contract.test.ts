import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migration = await readFile(
  resolve(process.cwd(), "supabase/migrations/20260914190000_eva_client_payment_snapshot.sql"),
  "utf8",
);
const forwardFix = await readFile(
  resolve(
    process.cwd(),
    "supabase/migrations/20260919201434_eva_client_payment_snapshot_url_pattern_forward_fix.sql",
  ),
  "utf8",
);

describe("patient payment snapshot contract", () => {
  it("is an authenticated, holder-only read model", () => {
    expect(migration).toContain("stable");
    expect(migration).toContain("security definer");
    expect(migration).toContain("private.eva_current_client_id(p_empresa_id, v_user)");
    expect(migration).toContain(
      "private.eva_clinic_exact_self_actor(p_empresa_id, v_holder, v_user)",
    );
    expect(migration).toContain("contract.source_lead_id = v_holder");
    expect(migration).not.toContain("coalesce(contract.source_lead_id");
    expect(migration).not.toContain("eva_client_relationship_active");
    expect(migration).toContain("from public, anon, service_role");
    expect(migration).toContain("to authenticated");
  });

  it("returns a payment URL only for the existing receipt-backed Asaas charge", () => {
    expect(migration).toContain("intent.status = 'CREATED'");
    expect(migration).toContain("installment.external_charge_id = intent.provider_payment_id");
    expect(migration).toContain("private.eva_finance_asaas_payment_correlations correlation");
    expect(migration).toContain("correlation.source_contract_id = contract.id");
    expect(migration).toContain("correlation.product_id = p_product_id");
    expect(migration).toContain("correlation.beneficiary_client_id = v_holder");
    expect(forwardFix).toContain("^https://(www[.])?asaas[.]com/");
    expect(forwardFix).not.toContain("^https://(www\\\\.)?asaas\\\\.com/");
  });

  it("does not issue, reconcile, or mutate a financial record", () => {
    expect(migration).not.toMatch(/eva_finance_accepted_sale_checkout_(claim|finish|unknown)/i);
    expect(migration).not.toMatch(/\b(insert|update|delete)\s+(into\s+)?(?:public|private)\./i);
    expect(migration).toContain("'externalEffects', false");
  });
});
