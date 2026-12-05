import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("saved report delivery contract", () => {
  it("keeps presets, opaque shares and schedules isolated in the database", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260714040022_create_report_presets_and_delivery_schedules.sql",
    );

    expect(migration).toContain("public.report_presets");
    expect(migration).toContain("public.report_shares");
    expect(migration).toContain("public.report_delivery_schedules");
    expect(migration).toContain("token_hash text NOT NULL UNIQUE");
    expect(migration).toContain("FOR UPDATE SKIP LOCKED");
    expect(migration).toContain("get_scheduled_report_snapshot");
    expect(migration).toContain("by_geography");
    expect(migration).toContain("campaign.user_id = p_user_id");
    expect(migration).not.toContain("report_payload := public.get_operational_report");
  });

  it("uses the durable e-mail worker instead of sending scheduled reports inline", async () => {
    const worker = await readProjectFile("supabase/functions/report-delivery-worker/index.ts");
    const emailWorker = await readProjectFile("supabase/functions/email-delivery-worker/index.ts");
    const scheduler = await readProjectFile("scripts/eva-scheduler.mjs");

    expect(worker).toContain('category: "report"');
    expect(worker).toContain('"email_delivery_outbox"');
    expect(worker).toContain('request.headers.get("x-eva-email-outbound-enabled") === "true"');
    expect(worker).not.toContain("https://api.resend.com");
    expect(emailWorker).toContain('outbox.category !== "report"');
    expect(scheduler).toContain('jobs.push("report-delivery-worker")');
  });

  it("requires a private JWT for management and an opaque token for public snapshots", async () => {
    const management = await readProjectFile("supabase/functions/report-presets/index.ts");
    const share = await readProjectFile("supabase/functions/report-share/index.ts");
    const config = await readProjectFile("supabase/config.toml");

    expect(management).toContain("await requireUser(request)");
    expect(management).toContain("sha256Hex(token)");
    expect(share).toContain("z.string().regex(/^[0-9a-f]{64}$/i)");
    expect(share).toContain("consume_public_simulator_rate_limit");
    expect(config).toContain("[functions.report-share]\nverify_jwt = false");
  });
});
