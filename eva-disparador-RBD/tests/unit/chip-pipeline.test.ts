import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  CHIP_PIPELINE_STEPS,
  daysBetween,
  evaluateChipBudget,
  evaluateNumberReadiness,
  nextStep,
  pairingOutcome,
  PROVIDER_FACING_STEPS,
  providerStepsEnabled,
  rampDailyLimit,
  slugifyInstanceName,
  TERMINAL_STATUSES,
  WARMUP_DAYS_BEFORE_ASSIGNED,
} from "../../supabase/functions/_shared/chipPipeline";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

describe("chip pipeline budget (owner budget + kill switch)", () => {
  const budget = {
    enabled: true,
    maxNumbersPerMonth: 5,
    maxMonthlyCostCents: 50_000,
    unitCostCents: 9_000,
  };

  it("refuses everything without an enabled budget", () => {
    expect(evaluateChipBudget(null, 0, 1)).toEqual({ allowed: false, code: "budget_disabled" });
    expect(evaluateChipBudget({ ...budget, enabled: false }, 0, 1)).toEqual({
      allowed: false,
      code: "budget_disabled",
    });
  });

  it("caps the number of chips per month", () => {
    expect(evaluateChipBudget(budget, 4, 1)).toEqual({
      allowed: true,
      usedAfter: 5,
      costAfterCents: 45_000,
    });
    expect(evaluateChipBudget(budget, 4, 2)).toEqual({
      allowed: false,
      code: "budget_numbers_exceeded",
    });
  });

  it("caps the monthly cost even when the count fits", () => {
    expect(evaluateChipBudget({ ...budget, unitCostCents: 20_000 }, 0, 3)).toEqual({
      allowed: false,
      code: "budget_cost_exceeded",
    });
  });
});

describe("chip pipeline steps", () => {
  it("walks the steps in order and stops at assigned", () => {
    expect(CHIP_PIPELINE_STEPS).toEqual([
      "queued",
      "number_requested",
      "number_ready",
      "instance_created",
      "pairing",
      "connected",
      "warming",
      "assigned",
    ]);
    expect(nextStep("queued")).toBe("number_requested");
    expect(nextStep("warming")).toBe("assigned");
    expect(nextStep("assigned")).toBeNull();
    expect(nextStep("failed")).toBeNull();
    expect([...TERMINAL_STATUSES]).toEqual(["assigned", "failed", "cancelled"]);
  });

  it("only the UAZAPI-facing steps need the provider flag", () => {
    expect([...PROVIDER_FACING_STEPS]).toEqual(["number_ready", "instance_created", "pairing"]);
    expect(providerStepsEnabled({})).toBe(false);
    expect(providerStepsEnabled({ CHIP_PIPELINE_PROVIDER_ENABLED: "false" })).toBe(false);
    expect(providerStepsEnabled({ CHIP_PIPELINE_PROVIDER_ENABLED: " TRUE " })).toBe(true);
  });

  it("waits for the governed Salvy purchase instead of buying", () => {
    expect(evaluateNumberReadiness({ status: null, inventoryItemId: null })).toEqual({
      ready: false,
      waitingFor: "salvy_approval_dispatch",
    });
    expect(evaluateNumberReadiness({ status: "approved", inventoryItemId: null })).toEqual({
      ready: false,
      waitingFor: "salvy_approval_dispatch",
    });
    expect(evaluateNumberReadiness({ status: "unknown", inventoryItemId: null })).toEqual({
      ready: false,
      waitingFor: "salvy_reconciliation",
    });
    expect(evaluateNumberReadiness({ status: "created", inventoryItemId: null })).toEqual({
      ready: false,
      waitingFor: "inventory_sync",
    });
    expect(evaluateNumberReadiness({ status: "created", inventoryItemId: "item-1" })).toEqual({
      ready: true,
      inventoryItemId: "item-1",
    });
    expect(evaluateNumberReadiness({ status: "reconciled_absent", inventoryItemId: null })).toEqual(
      {
        ready: false,
        failed: true,
        code: "salvy_request_reconciled_absent",
      },
    );
  });

  it("turns a provider answer into connected or waiting for the QR scan", () => {
    expect(pairingOutcome({ status: "connected", phone_number: "5541999990000" })).toEqual({
      state: "connected",
      phone: "5541999990000",
    });
    expect(
      pairingOutcome({
        status: "connecting",
        qr_code: "data:image/png;base64,x",
        pair_code: "ABCD-1234",
      }),
    ).toEqual({
      state: "waiting",
      qrCode: "data:image/png;base64,x",
      pairCode: "ABCD-1234",
    });
  });

  it("follows the warm-up ramp and never the 200 default", () => {
    expect(rampDailyLimit(0)).toBe(0);
    expect(rampDailyLimit(4)).toBe(20);
    expect(rampDailyLimit(10)).toBe(50);
    expect(rampDailyLimit(15)).toBe(80);
    expect(rampDailyLimit(40)).toBe(120);
    expect(WARMUP_DAYS_BEFORE_ASSIGNED).toBe(7);
    const now = new Date("2026-10-20T12:00:00Z");
    expect(daysBetween("2026-10-13T11:00:00Z", now)).toBe(7);
    expect(daysBetween(null, now)).toBe(0);
    expect(daysBetween("not-a-date", now)).toBe(0);
  });

  it("builds a safe UAZAPI instance name", () => {
    expect(slugifyInstanceName("Chip 41 #3 — Ágil", "ab12cd")).toBe("chip-41-3-agil-ab12cd");
    expect(slugifyInstanceName("###", "ab12cd")).toBe("chip-ab12cd");
  });
});

describe("chip pipeline migration and function contracts", () => {
  const sql = read("supabase/migrations/20261020000000_eva_chip_pipeline.sql");
  const fn = read("supabase/functions/chip-pipeline/index.ts");

  it("keeps the budget disabled by default and private", () => {
    expect(sql).toContain("enabled boolean not null default false");
    expect(sql).toContain(
      "revoke all on private.eva_chip_provisioning_budgets from public, anon, authenticated;",
    );
    expect(sql).toContain(
      "revoke all on private.eva_chip_pipeline_runs from public, anon, authenticated;",
    );
    expect(sql).toContain(
      "alter table private.eva_chip_provisioning_budgets enable row level security;",
    );
    expect(sql).toContain("alter table private.eva_chip_pipeline_runs enable row level security;");
  });

  it("restricts owner RPCs to the C-Level owner and step RPCs to the server", () => {
    expect(sql).toContain("private.eva_is_c_level_owner(v_user)");
    expect(sql).toContain("'integrations.salvy.manage'");
    for (const signature of [
      "eva_chip_budget_set(uuid,uuid,boolean,integer,bigint,bigint,integer,text)",
      "eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text)",
      "eva_chip_pipeline_cancel(uuid,uuid,text)",
      "eva_chip_pipeline_overview(uuid)",
    ]) {
      expect(sql).toContain(`grant execute on function public.${signature} to authenticated;`);
      expect(sql).toContain(
        `revoke all on function public.${signature} from public, anon, service_role;`,
      );
    }
    for (const signature of [
      "eva_chip_pipeline_claim_step(uuid)",
      "eva_chip_pipeline_record_step(uuid,text,jsonb,text)",
      "eva_chip_pipeline_attach_agent(uuid)",
    ]) {
      expect(sql).toContain(`grant execute on function public.${signature} to service_role;`);
      expect(sql).toContain(
        `revoke all on function public.${signature} from public, anon, authenticated;`,
      );
    }
  });

  it("checks the kill switch inside every server step", () => {
    expect(sql.match(/Chip budget disabled \(kill switch\)/g)?.length).toBe(2);
    expect(sql).toContain("Chip budget is not enabled");
    expect(sql).toContain("Chip budget exceeded");
  });

  it("never buys a number or sends a message itself", () => {
    expect(fn).not.toMatch(/createSalvyVirtualPhoneAccount|salvyRequest\(|sendText|sendMedia/);
    expect(fn).toContain('rpc("eva_salvy_provision_batch"');
    expect(fn).toContain('"chip_pipeline_provider_disabled"');
    expect(fn).toContain('rpc("eva_chip_pipeline_claim_step"');
    expect(fn).toContain('rpc("eva_chip_pipeline_attach_agent"');
  });

  it("does not replace the agent's existing pool when a chip joins", () => {
    const attach = sql.slice(sql.indexOf("function public.eva_chip_pipeline_attach_agent"));
    expect(attach.slice(0, attach.indexOf("$$;"))).not.toContain("save_agent_device_pool(");
    expect(sql).toContain("on conflict (agent_id, device_id) do update");
  });
});
