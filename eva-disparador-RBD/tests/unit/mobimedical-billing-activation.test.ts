import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const root = process.cwd();
const migration = await readFile(
  resolve(root, "supabase/migrations/20260909175924_mobimedical_billing_activation_command.sql"),
  "utf8",
);
const edge = await readFile(
  resolve(root, "supabase/functions/eva-finance-mobimedical-billing/index.ts"),
  "utf8",
);
const config = await readFile(resolve(root, "supabase/config.toml"), "utf8");
const inventory = await readFile(
  resolve(root, "supabase/functions/inventory.extensions.json"),
  "utf8",
);

describe("MobiMedical billing activation command", () => {
  it("is a service-only, C-Level financial command rather than a browser write", () => {
    expect(migration).toContain("auth.role() is distinct from 'service_role'");
    expect(migration).toContain("private.eva_is_c_level_owner(v_actor)");
    expect(migration).toContain(
      "private.eva_has_capability(p_empresa_id,'finance.management.manage',v_actor)",
    );
    expect(migration).toContain("revoke all on function public.eva_mobimedical_billing_set");
    expect(migration).toContain("grant execute on function public.eva_mobimedical_billing_set");
    expect(edge).toContain("requireUser(request)");
    expect(edge).toContain('createServiceClient().rpc("eva_mobimedical_billing_set"');
  });

  it("requires an explicit live-sales acknowledgement and keeps provider effects out", () => {
    expect(edge).toContain("acknowledge_live_sales: z.literal(true).optional()");
    expect(edge).toContain("billing_activation_ack_required");
    expect(migration).toContain("p_acknowledge_live_sales is not true");
    expect(migration).toContain("'externalEffects',false");
    expect(migration).not.toMatch(/https?:\/\/|asaas\.com|fetch\(/i);
  });

  it("fail-closes activation unless the global product has one live approved company scope", () => {
    expect(migration).toContain("v_eligible_companies<>1");
    expect(migration).toContain("v_settings.gateway_provider is distinct from 'asaas'");
    expect(migration).toContain("v_settings.gateway_mode is distinct from 'live'");
    expect(migration).toContain("private.eva_finance_offer_sale_hash(o)");
    expect(migration).toContain("finance.offer.sale-binding.approved");
    expect(migration).toContain("eva_finance_tenant_legal_identities");
    expect(migration).toContain("mobimedical_billing_scope_ambiguous");
  });

  it("records an idempotent command and event while registering the authenticated function", () => {
    expect(migration).toContain("mobimedical_billing_idempotency_conflict");
    expect(migration).toContain("v_existing.payload is distinct from v_payload");
    expect(migration).toContain(
      "pg_advisory_xact_lock(hashtextextended('finance.mobimedical.billing',0))",
    );
    expect(migration).toContain("insert into public.eva_commands");
    expect(migration).toContain("insert into public.eva_event_ledger");
    expect(config).toContain("[functions.eva-finance-mobimedical-billing]\nverify_jwt = true");
    expect(inventory).toContain('"eva-finance-mobimedical-billing"');
  });
});
