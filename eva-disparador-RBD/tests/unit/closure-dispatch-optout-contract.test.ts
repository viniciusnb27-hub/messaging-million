import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("closure dispatch opt-out contract", () => {
  it("records canonical tenant suppression before inbound work can be queued", async () => {
    const inbound = await readProjectFile("supabase/functions/_shared/inbound.ts");
    const helper = await readProjectFile("supabase/functions/_shared/optout.ts");
    const migration = await readProjectFile(
      "supabase/migrations/20260906161624_eva_closure_dispatch_optout.sql",
    );

    expect(inbound).toContain("isInboundOptoutRequest(input.content)");
    expect(inbound.indexOf("isInboundOptoutRequest(input.content)")).toBeLessThan(
      inbound.indexOf("const jobId = await enqueueInboundMessageJob"),
    );
    expect(helper).toContain("/^stop(?:\\b|$)/");
    expect(helper).toContain("/^para[.!?\\s]*$/");
    expect(helper).toContain("nao quero receber");
    expect(migration).toContain("eva_record_inbound_optout");
    expect(migration).toContain("unique (empresa_id, event_key)");
    expect(migration).toContain("crm_contact_suppressions");
    expect(migration).toContain("pg_advisory_xact_lock");
    expect(migration).toContain("where not exists (");
    expect(migration).toContain("revoke all on function public.eva_record_inbound_optout");
  });

  it("does not send a farewell after an opt-out closes a conversation", async () => {
    const processor = await readProjectFile("supabase/functions/process-message/index.ts");
    const optoutStart = processor.indexOf("if (isDisinterest)");
    const optoutEnd = processor.indexOf("// --- APPOINTMENT REMINDER", optoutStart);
    const optoutBlock = processor.slice(optoutStart, optoutEnd);

    expect(optoutBlock).toContain("persistInboundOptout");
    expect(optoutBlock).toContain('status: "closed"');
    expect(optoutBlock).not.toContain("sendAutomaticText");
    expect(optoutBlock).not.toContain("goodbyeMsg");
  });

  it("rechecks active tenant membership before either provider boundary", async () => {
    const blast = await readProjectFile("supabase/functions/blast-processor/index.ts");
    const email = await readProjectFile("supabase/functions/email-delivery-worker/index.ts");

    expect(blast).toContain("membership_revoked");
    expect(blast).toContain(
      "hasActiveCampaignMembership(client, campaign.empresa_id, campaign.user_id)",
    );
    expect(blast.indexOf("membership_revoked")).toBeLessThan(
      blast.indexOf('rpc("claim_blast_contacts"'),
    );
    expect(email).toContain("hasActiveCampaignMembership");
    expect(email).toContain("membership_revoked");
    expect(email.indexOf("membership_revoked")).toBeLessThan(email.lastIndexOf("sendResendEmail"));
  });

  it("makes repeated Inbox clicks use the same governed receipt instead of a second provider call", async () => {
    const sender = await readProjectFile("supabase/functions/send-message/index.ts");
    const inbox = [
      await readProjectFile("src/components/inbox/useManualSend.ts"),
      await readProjectFile("src/components/inbox/manual-send.ts"),
    ].join("\n");
    const delivery = await readProjectFile("supabase/functions/_shared/messageDelivery.ts");

    expect(sender).toContain("idempotency_key");
    expect(sender).toContain("deliverTextMessage");
    expect(sender).not.toContain("sendText(");
    expect(inbox).toContain("sessionStorage");
    expect(inbox).toContain("resolveManualSendAttempt");
    expect(inbox).toContain("idempotency_key: idempotencyKey");
    expect(delivery).toContain('code: uncertain ? "idempotent_delivery_uncertain"');
  });

  it("keeps ambiguous campaign deliveries terminal for browser resolution", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260906161624_eva_closure_dispatch_optout.sql",
    );

    const start = migration.indexOf("create or replace function public.start_blast_campaign");
    const blast = migration.slice(
      start,
      migration.indexOf("create or replace function public.resolve_email_delivery", start),
    );
    const email = migration.slice(
      migration.indexOf("create or replace function public.resolve_email_delivery"),
    );

    expect(blast).toContain("member.active");
    expect(blast).toContain("for share");
    expect(blast).toContain("Resolve unknown deliveries before restarting the campaign");
    expect(blast).toContain(
      "Unknown delivery requires provider reconciliation; only cancellation is allowed",
    );
    expect(blast).toContain("p_resolution in ('mark_sent', 'retry')");
    expect(blast).toContain("status = 'cancelled'");
    expect(email).toContain("member.active");
    expect(email).toContain("p_resolution in ('mark_accepted', 'retry')");
    expect(email).toContain(
      "Unknown delivery requires provider reconciliation; only cancellation is allowed",
    );
    expect(email).toContain("status = 'cancelled'");
  });
});

describe("opt-out never becomes a seller lead", () => {
  it("closes opted-out and blacklisted conversations without transfer-on-pause", async () => {
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");
    const optoutBranch = processMessage.slice(
      processMessage.indexOf("if (isDisinterest) {"),
      processMessage.indexOf("// --- APPOINTMENT REMINDER REPLY DETECTION ---"),
    );
    const blacklistBranch = processMessage.slice(
      processMessage.indexOf("if (isBlacklisted) {"),
      processMessage.indexOf("// --- Early return for already-transferred conversations ---"),
    );

    expect(optoutBranch).toContain("persistInboundOptout");
    expect(optoutBranch).toContain('status: "closed"');
    expect(blacklistBranch).toContain('status: "closed"');
    for (const branch of [optoutBranch, blacklistBranch]) {
      expect(branch).not.toContain("invokeTransferOnPause");
      expect(branch).not.toContain("handoffConversationInsideEva");
    }
    expect(processMessage).not.toContain("functions/v1/transfer-on-pause");
  });
});
