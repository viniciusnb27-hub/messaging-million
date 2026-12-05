import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("governed CRM lead conversation reconciliation", () => {
  const migrationPath =
    "supabase/migrations/20260909002317_eva_crm_lead_conversation_reconciliation.sql";

  it("requires C-Level customer scope, an exact prior link, and canonical-phone equivalence", () => {
    const migration = read(migrationPath);

    expect(migration).toContain("eva_is_c_level_owner");
    expect(migration).toContain("eva_can_read_customer360");
    expect(migration).toContain(
      "v_lead.conversation_id is distinct from p_expected_conversation_id",
    );
    expect(migration).toContain("Target conversation must be active in the same company");
    expect(migration).toContain(
      "Target conversation does not match the lead canonical phone identity",
    );
    expect(migration).toContain("Target conversation is already bound to another CRM lead");
  });

  it("records an idempotent command, CRM audit, and event without provider effects", () => {
    const migration = read(migrationPath);

    expect(migration).toContain("crm.lead.conversation.reconcile");
    expect(migration).toContain("Conversation reconciliation idempotency conflict");
    expect(migration).toContain("crm_lead_audit_events");
    expect(migration).toContain("crm.lead.conversation.reconciled");
    expect(migration).toContain("'externalEffects', false");
    expect(migration).not.toMatch(/send-message|asaas|mobmedical|createPatient/i);
  });

  it("lets the CRM surface offer only the sole eligible candidate through the RPC", () => {
    const tab = read("src/components/crm/lead-tabs/ConversationTab.tsx");
    const sheet = read("src/components/crm/LeadSheet.tsx");

    expect(tab).toContain('"eva_crm_lead_conversation_reconciliation_context"');
    expect(tab).toContain('"eva_crm_relink_lead_conversation"');
    expect(tab).toContain("context.candidateCount !== 1");
    expect(tab).toContain("Reconciliar conversa ativa");
    expect(sheet).toContain("onReconciled={refreshLead}");
  });
});
