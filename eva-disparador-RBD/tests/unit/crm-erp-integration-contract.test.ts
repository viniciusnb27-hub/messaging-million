import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const root = resolve(import.meta.dirname, "../..");
const commercialMigrationPath =
  "supabase/migrations/20260714120000_crm_erp_commercial_integration.sql";
const workerMigrationPath =
  "supabase/migrations/20260717164735_crm_erp_outbox_worker_after_commercial.sql";
const migration = readFileSync(resolve(root, commercialMigrationPath), "utf8");
const command = readFileSync(resolve(root, "supabase/functions/erp-crm-command/index.ts"), "utf8");
const webhook = readFileSync(resolve(root, "supabase/functions/erp-crm-webhook/index.ts"), "utf8");
const worker = readFileSync(
  resolve(root, "supabase/functions/erp-crm-outbox-worker/index.ts"),
  "utf8",
);
const workerMigration = readFileSync(resolve(root, workerMigrationPath), "utf8");
const workerRunner = readFileSync(resolve(root, "scripts/run-erp-crm-outbox-worker.sh"), "utf8");

describe("CRM ERP integration contract", () => {
  it("creates an isolated nine-stage pipeline without updating existing leads", () => {
    expect(migration).toContain("Vendas ERP & Clínica");
    expect(
      migration.match(
        /'Novo qualificado'|'Diagnóstico'|'Proposta'|'Trial ativo'|'Conversão \/ fechamento'|'Aguardando ERP'|'Aguardando pagamento'|'Ativo \/ ganho'|'Perdido \/ cancelado'/g,
      ),
    ).toHaveLength(9);
    expect(migration).not.toMatch(/UPDATE\s+public\.crm_leads\s+SET\s+pipeline_id/i);
  });

  it("queues ERP commands without exposing credentials and uses idempotency", () => {
    expect(command).toContain("requireUser(request)");
    expect(command).toContain('"eva_external_effect_allowed"');
    expect(command).toContain('p_effect: "erp"');
    expect(command).toContain('"external_effect_disabled"');
    expect(command).toContain('rpc("enqueue_erp_integration_outbox_for_service"');
    expect(command).toContain("p_idempotency_key:");
    expect(command).not.toMatch(/ERP_CRM_API_KEY|ERP_API_URL|x-api-key|VITE_ERP/);
    expect(command).toContain("Math.round(input.amount * 100)");
    expect(command).toContain("estimatedValueCents: cents");
    expect(command).toContain("valueCents: cents");
  });

  it("does not let authenticated browsers mutate the outbox", () => {
    expect(migration).toContain(
      "REVOKE INSERT, UPDATE, DELETE ON public.crm_erp_integrations, public.erp_integration_outbox FROM authenticated",
    );
    expect(migration).toContain("ENABLE ROW LEVEL SECURITY");
  });

  it("requires signed, fresh ERP webhooks", () => {
    expect(webhook).toContain("ERP_CRM_WEBHOOK_SECRET");
    expect(webhook).toContain("stale_signature");
    expect(webhook).toContain("hmacSha256Hex(secret");
    expect(webhook).toContain('from("erp_webhook_events").insert');
    expect(webhook).toContain("paymentConfirmedAt is required to activate a sale.");
  });

  it("applies the worker after the commercial outbox schema", () => {
    expect(workerMigrationPath > commercialMigrationPath).toBe(true);
    expect(workerMigration).toContain("ALTER TABLE public.erp_integration_outbox");
    expect(workerMigration).toContain("FOR UPDATE SKIP LOCKED");
  });

  it("retries CRM to ERP deliveries only from an authenticated guarded worker", () => {
    expect(worker).toContain("requireInternalOrServiceRole(request)");
    expect(worker).toContain('"eva_external_effect_mode"');
    expect(worker).toContain('"x-eva-erp-outbox-enabled"');
    expect(worker).toContain('rpc("claim_erp_integration_outbox"');
    expect(worker).toContain('"x-idempotency-key"');
    expect(worker).toContain('rpc("fail_erp_integration_outbox_delivery"');
    expect(worker).not.toMatch(/whatsapp|blast|send-message|campaign/i);
    expect(workerMigration).toContain("processing' AND (claimed_at IS NULL");
    expect(workerMigration).toContain(
      "GRANT EXECUTE ON FUNCTION public.claim_erp_integration_outbox",
    );
    expect(workerRunner).toContain("x-eva-internal-secret");
    expect(workerRunner).not.toMatch(/send-message|blast|whatsapp|campaign/i);
  });
});
