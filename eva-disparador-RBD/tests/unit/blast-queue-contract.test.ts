import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("blast delivery queue contract", () => {
  it("counts replies as delivered and prevents duplicate sends after a reply", async () => {
    const processor = await readProjectFile("supabase/functions/blast-processor/index.ts");
    const worker = await readProjectFile("workers/eva-queue/src/handlers/blast-contact.ts");
    const refresh = processor.slice(
      processor.indexOf("async function refreshCampaign("),
      processor.indexOf("async function refreshCampaign(") + 1800,
    );
    expect(refresh).toContain('.in("status", ["sent", "replied"])');
    for (const source of [processor, worker]) {
      expect(source).not.toContain('.eq("status", "sent")');
      expect(source).toContain('.in("status", ["sent", "replied"])');
    }
  });

  it("claims due contacts atomically without Edge Function sleeps", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260713010728_create_blast_delivery_queue.sql",
    );

    expect(migration).toContain("FOR UPDATE OF contact SKIP LOCKED");
    expect(migration).toContain("CREATE OR REPLACE FUNCTION public.claim_blast_contacts");
    expect(migration).toContain("contact.status = 'processing'");
  });

  it("requires explicit resolution for unknown delivery", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260713010728_create_blast_delivery_queue.sql",
    );

    expect(migration).toContain("p_resolution NOT IN ('mark_sent', 'retry', 'cancel')");
    expect(migration).toContain("status = 'delivery_unknown'");
    expect(migration).toContain("CREATE TABLE IF NOT EXISTS public.blast_delivery_attempts");
  });

  it("blocks campaign restart and preserves the attempted device while delivery is unknown", async () => {
    const safetyMigration = await readProjectFile(
      "supabase/migrations/20260713015734_create_inbound_routing_conflicts.sql",
    );
    const processor = await readProjectFile("supabase/functions/blast-processor/index.ts");

    expect(safetyMigration).toContain("Resolve unknown deliveries before restarting the campaign");
    expect(safetyMigration).toContain("CREATE OR REPLACE FUNCTION public.control_blast_campaign");
    expect(safetyMigration).toContain("Cancelamento em andamento; envios já iniciados");
    expect(safetyMigration).toContain("cancel_requested");
    expect(processor).toContain('status: "delivery_unknown"');
    expect(processor).toContain("sent_device_id: device.id");
    expect(processor).toContain('.eq("status", "processing")');
  });

  it("keeps delivery_unknown terminal when a paused campaign receives a stale job", async () => {
    const handler = await readProjectFile("workers/eva-queue/src/handlers/blast-contact.ts");
    const unknownGuard = handler.indexOf('if (contact.status === "delivery_unknown")');
    const pausedCampaignGuard = handler.indexOf('if (campaign.status !== "running")');

    expect(unknownGuard).toBeGreaterThan(-1);
    expect(pausedCampaignGuard).toBeGreaterThan(-1);
    expect(unknownGuard).toBeLessThan(pausedCampaignGuard);
  });

  it("preserves historical device bindings in draining mode", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260713010728_create_blast_delivery_queue.sql",
    );
    const wizard = await readProjectFile("src/pages/AgentWizard.tsx");

    expect(migration).toContain("lifecycle IN ('active', 'draining')");
    expect(migration).toContain("CREATE OR REPLACE FUNCTION public.save_agent_device_pool");
    expect(wizard).toContain('rpc("save_agent_device_pool"');
    expect(wizard).not.toContain('.from("agent_devices")\n            .delete()');
    expect(wizard).toContain('.eq("lifecycle", "active")');
    expect(wizard).toContain('row.lifecycle === "active"');
    expect(wizard).toContain('row.agents?.status === "active"');
    expect(wizard).toContain("agents!inner(id, name, status, type)");
    expect(wizard).toContain("row.agents?.type === wizardData.type");
  });

  it("selects EVA inventory by active empresa assignment, never by the legacy device creator", async () => {
    const [processor, handler] = await Promise.all([
      readProjectFile("supabase/functions/blast-processor/index.ts"),
      readProjectFile("workers/eva-queue/src/handlers/blast-contact.ts"),
    ]);

    for (const source of [processor, handler]) {
      expect(source).toContain('from("device_empresa_assignments")');
      expect(source).toContain('.eq("empresa_id", campaign.empresa_id)');
      expect(source).toContain('.is("released_at", null)');
      expect(source).not.toContain("device.user_id === campaign.user_id");
      expect(source).not.toContain("device.user_id !== campaign.user_id");
    }
  });

  it("runs short-lived workers from a dedicated scheduler container", async () => {
    const scheduler = await readProjectFile("scripts/eva-scheduler.mjs");
    const compose = await readProjectFile("docker-compose.yml");

    expect(scheduler).toContain('"blast-processor"');
    expect(scheduler).toContain('"process-message-worker"');
    expect(scheduler).toContain('"followup-cron"');
    expect(scheduler).toContain('"appointment-reminders-cron"');
    expect(scheduler).toContain("MIN_INTERVAL_MS = 5_000");
    expect(scheduler).toContain("SUPABASE_SERVICE_ROLE_KEY");
    expect(scheduler).toContain('job === "asaas-payment-inbox-worker"');
    expect(scheduler).toContain('"x-eva-internal-secret": config.asaasInboxWorkerSecret');
    expect(scheduler).toContain('process.argv[2] ?? "run"');
    expect(compose).toContain("eva-staging-scheduler:");
    expect(compose).toContain("eva-production-scheduler:");
    expect(compose).toContain('"healthcheck"');
  });
});
