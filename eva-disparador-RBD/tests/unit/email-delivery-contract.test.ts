import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("e-mail delivery contract", () => {
  it("keeps campaign recipients, consent and the outbox in the database", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260714032141_create_email_delivery_foundation.sql",
    );

    for (const table of [
      "email_templates",
      "email_campaigns",
      "email_campaign_recipients",
      "email_delivery_outbox",
      "email_delivery_events",
      "email_subscriptions",
      "email_suppressions",
    ]) {
      expect(migration).toContain(`public.${table}`);
    }
    expect(migration).toContain("FOR UPDATE OF outbox SKIP LOCKED");
    expect(migration).toContain("recipient.consented_at IS NOT NULL");
    expect(migration).toContain("CREATE OR REPLACE FUNCTION public.resolve_email_delivery");
  });

  it("uses a provider idempotency key and never sends through the browser", async () => {
    const helper = await readProjectFile("supabase/functions/_shared/providers/email.ts");
    const worker = await readProjectFile("supabase/functions/email-delivery-worker/index.ts");
    const campaigns = await readProjectFile("supabase/functions/email-campaigns/index.ts");

    expect(helper).toContain('"Idempotency-Key": input.idempotencyKey');
    expect(helper).toContain("List-Unsubscribe-Post");
    expect(worker).toContain('request.headers.get("x-eva-email-outbound-enabled") === "true"');
    expect(worker).toContain('status === "delivery_unknown"');
    expect(worker).toContain("mesma chave de idempot");
    expect(campaigns).not.toContain('fetch("https://api.resend.com');
    expect(campaigns).toContain('if (input.action === "send_test")');
  });

  it("requires a raw Svix signature and deduplicates provider events", async () => {
    const webhook = await readProjectFile("supabase/functions/resend-webhook/index.ts");
    const webhookProcess = await readProjectFile("supabase/functions/resend-webhook/process.ts");
    const unsubscribe = await readProjectFile("supabase/functions/email-unsubscribe/index.ts");

    expect(webhook).toContain("readLimitedText(request)");
    expect(webhook).toContain("verifyResendWebhookSignature");
    expect(webhook).toContain('request.headers.get("svix-id")');
    expect(webhook).toContain("recordAndApplyResendEvent(");
    expect(webhookProcess).toContain('onConflict: "provider_event_id"');
    expect(unsubscribe).toContain("unsubscribe_token_hash");
    expect(unsubscribe).toContain('reason: "unsubscribe"');
    expect(unsubscribe).toContain('if (request.method === "GET")');
    expect(unsubscribe).toContain("redirectToConfirmationPage(token)");
  });

  it("scopes consent and suppression by empresa, matching the unique keys", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20261103150000_eva_email_consent_empresa_scope.sql",
    );
    const worker = await readProjectFile("supabase/functions/email-delivery-worker/index.ts");
    const unsubscribe = await readProjectFile("supabase/functions/email-unsubscribe/index.ts");

    expect(migration).toContain("on conflict (empresa_id, email, topic) do nothing");
    expect(migration).toContain("select campaign_row.empresa_id, p_user_id, incoming.email");
    expect(migration).not.toMatch(/subscription\.user_id|suppression\.user_id/);
    expect(worker).not.toMatch(/\.eq\("user_id", outbox\.user_id\)/);
    expect(unsubscribe).toContain('onConflict: "empresa_id,email,topic"');
    expect(unsubscribe).toContain('onConflict: "empresa_id,email"');
    expect(unsubscribe).not.toContain('onConflict: "user_id');
  });

  it("runs the e-mail worker as a short scheduler job with outbound disabled by default", async () => {
    const scheduler = await readProjectFile("scripts/eva-scheduler.mjs");
    const example = await readProjectFile(".env.example");

    expect(scheduler).toContain('"email-delivery-worker"');
    expect(scheduler).toContain('"x-eva-email-outbound-enabled"');
    expect(example).toContain("EMAIL_OUTBOUND_ENABLED=false");
    expect(example).toContain("RESEND_API_KEY=");
    expect(example).toContain("RESEND_WEBHOOK_SECRET=");
  });
});
