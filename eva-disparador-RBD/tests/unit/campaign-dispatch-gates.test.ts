import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("campaign dispatch gates", () => {
  it("uses a canonical approval record, current memberships, current effect, and claim ownership", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260905032903_eva_campaign_dispatch_preproduction.sql",
    );

    expect(migration).toContain("private.eva_campaign_dispatch_ready");
    expect(migration).toContain("private.eva_external_effect_allowed_internal");
    expect(migration).toContain("member.active and member.role in ('admin', 'campaign_approver')");
    expect(migration).toContain("approval.status = 'approved'");
    expect(migration).toContain(
      "contact.status = 'processing' and contact.claim_token = p_claim_token",
    );
    expect(migration).toContain("outbox.status = 'sending' and outbox.claim_token = p_claim_token");
    expect(migration).toContain("auth.role() is distinct from 'service_role'");
    expect(migration).toContain("v_status is distinct from 'running'");
    expect(migration).toContain("is not true then");
    expect(migration).not.toContain("campaign.approval_status");
  });

  it("keeps workflow writes and allows only qualified creator approval for both channels", async () => {
    const [baseMigration, selfApprovalMigration, allChannelApprovalMigration] = await Promise.all([
      readProjectFile("supabase/migrations/20260905032903_eva_campaign_dispatch_preproduction.sql"),
      readProjectFile("supabase/migrations/20260907113000_eva_whatsapp_creator_approval.sql"),
      readProjectFile(
        "supabase/migrations/20260907123000_eva_campaign_creator_approval_and_default_consent.sql",
      ),
    ]);

    expect(baseMigration).toContain("campaign_approval_state_must_use_workflow");
    expect(selfApprovalMigration).toContain(
      "p_campaign_kind = 'email' and v_owner_id is not distinct from auth.uid()",
    );
    expect(allChannelApprovalMigration).not.toContain(
      "p_campaign_kind = 'email' and v_owner_id is not distinct from auth.uid()",
    );
    expect(allChannelApprovalMigration).not.toContain(
      "p_campaign_kind = 'email' and v_reviewer_id = v_owner_id",
    );
    expect(allChannelApprovalMigration).toContain(
      "member.active and member.role in ('admin', 'campaign_approver')",
    );
    expect(allChannelApprovalMigration).toContain(
      "p_decision = 'revoked' and v_prior_status <> 'approved'",
    );
    expect(allChannelApprovalMigration).toContain(
      "p_decision in ('approved', 'rejected') and v_prior_status <> 'requested'",
    );
    expect(allChannelApprovalMigration).toContain("eva_default_campaign_consent_for_lead");
    expect(allChannelApprovalMigration).toContain("old.preference = 'opted_out'");
  });

  it("places the dispatch RPC before every provider transport and routes test e-mail through server enqueue", async () => {
    const [queueWorker, legacyWorker, emailWorker, emailCampaigns] = await Promise.all([
      readProjectFile("workers/eva-queue/src/handlers/blast-contact.ts"),
      readProjectFile("supabase/functions/blast-processor/index.ts"),
      readProjectFile("supabase/functions/email-delivery-worker/index.ts"),
      readProjectFile("supabase/functions/email-campaigns/index.ts"),
    ]);

    expect(queueWorker.indexOf("eva_campaign_dispatch_authorize")).toBeLessThan(
      queueWorker.indexOf("dispatchTextThroughProvider("),
    );
    expect(legacyWorker.lastIndexOf("eva_campaign_dispatch_authorize")).toBeLessThan(
      legacyWorker.indexOf("sendText(device"),
    );
    expect(emailWorker.indexOf("eva_campaign_dispatch_authorize")).toBeLessThan(
      emailWorker.indexOf("sendResendEmail({"),
    );
    expect(emailCampaigns).toContain('service.rpc("eva_enqueue_email_campaign_test"');
    expect(emailCampaigns).not.toContain('.from("email_delivery_outbox")\n        .insert(');
  });
});
