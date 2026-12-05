import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  ALL_DEVICES_EXHAUSTED_RETRY_MS,
  drawDevice,
  eligibleDevices,
  isCampaignScopedDenial,
  isDeviceScopedDenial,
  PAUSE_CODE_NO_HEALTHY_DEVICE,
  PAUSE_MESSAGE_NO_HEALTHY_DEVICE,
  remainingCapacity,
} from "../../supabase/functions/_shared/blastDeviceRotation";
import { resumeCampaignsAfterDeviceRecovery } from "../../supabase/functions/_shared/deviceRecovery";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const chip = (
  id: string,
  overrides: Partial<Parameters<typeof eligibleDevices>[0][number]> = {},
) => ({
  id,
  status: "connected",
  health_score: 1,
  weight: 1,
  daily_limit: 50,
  sent_today: 0,
  circuit_open_until: null,
  ...overrides,
});

describe("chip rotation on dispatch denials", () => {
  it("rotates on chip-only denials and keeps pausing on campaign denials", () => {
    for (const reason of [
      "device_daily_capacity_exhausted",
      "device_not_dispatchable",
      "device_product_mismatch",
    ]) {
      expect(isDeviceScopedDenial(reason)).toBe(true);
      expect(isCampaignScopedDenial(reason)).toBe(false);
    }
    for (const reason of [
      "reservation_unavailable",
      "previous_delivery_reserved",
      "previous_delivery_unknown",
      "previous_delivery_confirmed",
    ]) {
      expect(isCampaignScopedDenial(reason)).toBe(true);
      expect(isDeviceScopedDenial(reason)).toBe(false);
    }
    expect(isDeviceScopedDenial(undefined)).toBe(false);
    expect(isDeviceScopedDenial("dispatch_not_authorized")).toBe(false);
  });

  it("excludes the denied chip and draws the next eligible one", () => {
    const pool = [chip("a"), chip("b"), chip("c", { status: "disconnected" })];
    expect(eligibleDevices(pool, new Set()).map((d) => d.id)).toEqual(["a", "b"]);
    expect(drawDevice(pool, new Set(["a"]), () => 0.5)?.id).toBe("b");
    expect(drawDevice(pool, new Set(["a", "b"]), () => 0.5)).toBeNull();
  });

  it("never draws a chip that is full, disconnected or inside its circuit window", () => {
    const now = Date.parse("2026-10-20T12:00:00Z");
    const pool = [
      chip("full", { sent_today: 50 }),
      chip("tripped", { circuit_open_until: "2026-10-20T12:05:00Z" }),
      chip("recovered", { circuit_open_until: "2026-10-20T11:00:00Z" }),
    ];
    expect(eligibleDevices(pool, new Set(), now).map((d) => d.id)).toEqual(["recovered"]);
    expect(remainingCapacity(pool, now)).toBe(50);
  });

  it("weights the draw by weight × health × headroom", () => {
    const pool = [chip("tired", { health_score: 0.1, sent_today: 45 }), chip("fresh")];
    // tired weight = 1 × 0.1 × 0.1 = 0.01; fresh = 1. A low cursor lands on tired only.
    expect(drawDevice(pool, new Set(), () => 0.001)?.id).toBe("tired");
    expect(drawDevice(pool, new Set(), () => 0.5)?.id).toBe("fresh");
  });

  it("retries later instead of pausing when every chip is out for the day", () => {
    expect(ALL_DEVICES_EXHAUSTED_RETRY_MS).toBe(30 * 60_000);
    expect(PAUSE_CODE_NO_HEALTHY_DEVICE).toBe("no_healthy_device");
    expect(PAUSE_MESSAGE_NO_HEALTHY_DEVICE).toBe("Nenhum dispositivo saudável está disponível.");
  });
});

describe("campaign resume after chip recovery", () => {
  const rpcClient = (
    result: { data: unknown; error: { code?: string } | null },
    calls: string[],
  ) => ({
    rpc: (fn: string, args: Record<string, unknown>) => {
      calls.push(`${fn}:${String(args.p_device_id)}`);
      return Promise.resolve(result);
    },
  });

  it("reports how many campaigns the database resumed", async () => {
    const calls: string[] = [];
    const receipt = await resumeCampaignsAfterDeviceRecovery(
      rpcClient({ data: { resumedCampaigns: 2 }, error: null }, calls),
      "dev-1",
    );
    expect(receipt).toEqual({ resumedCampaigns: 2 });
    expect(calls).toEqual(["eva_blast_resume_after_device_recovery:dev-1"]);
  });

  it("never fails the caller when the RPC is missing (function deployed before the migration)", async () => {
    const receipt = await resumeCampaignsAfterDeviceRecovery(
      rpcClient({ data: null, error: { code: "PGRST202" } }, []),
      "dev-1",
    );
    expect(receipt).toEqual({ resumedCampaigns: 0, skipped: "rpc_missing" });
    const thrown = await resumeCampaignsAfterDeviceRecovery(
      { rpc: () => Promise.reject(new Error("boom")) },
      "dev-1",
    );
    expect(thrown).toEqual({ resumedCampaigns: 0, skipped: "rpc_error" });
  });
});

describe("chip health source contracts", () => {
  const processor = read("supabase/functions/blast-processor/index.ts");
  const migration = read("supabase/migrations/20261020000100_eva_blast_campaign_auto_resume.sql");

  it("blast-processor rotates chips through the shared rules and records the pause code", () => {
    expect(processor).toContain("drawDevice(pool, excludedDevices)");
    expect(processor).toContain("isDeviceScopedDenial(dispatchAuthorization?.reason)");
    expect(processor).toContain("pause_code: PAUSE_CODE_NO_HEALTHY_DEVICE");
    expect(processor).toContain('outcome: "all_devices_exhausted"');
    expect(processor).not.toContain("function pickWeightedDevice");
    // A fresh attempt key per reservation attempt: a denied lease never collides.
    expect(processor).toContain("deviceAttemptKey = crypto.randomUUID();");
  });

  it("the three connected paths call the resume helper", () => {
    for (const fn of ["uazapi-webhook", "device-connect", "device-status"]) {
      const source = read(`supabase/functions/${fn}/index.ts`);
      expect(source, fn).toContain("resumeCampaignsAfterDeviceRecovery(");
    }
  });

  it("the resume RPC is service-role only and touches only no_healthy_device pauses", () => {
    expect(migration).toContain("add column if not exists pause_code text");
    expect(migration).toContain("and c.pause_code = 'no_healthy_device'");
    expect(migration).toContain("b.lifecycle = 'active'");
    expect(migration).toContain("x.released_at is null");
    expect(migration).toContain(
      "revoke all on function public.eva_blast_resume_after_device_recovery(uuid) from public, anon, authenticated;",
    );
    expect(migration).toContain(
      "grant execute on function public.eva_blast_resume_after_device_recovery(uuid) to service_role;",
    );
    expect(migration).not.toMatch(/sendText|OUTBOUND_MESSAGES_ENABLED/);
  });
});
