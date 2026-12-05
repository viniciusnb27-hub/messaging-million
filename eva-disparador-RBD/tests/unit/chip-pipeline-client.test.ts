import { describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: vi.fn() } },
}));

import {
  CHIP_STATUS_LABELS,
  chipPipelineErrorMessage,
  formatCentsBRL,
  runActionLabel,
  WAITING_LABELS,
} from "@/lib/eva/chip-pipeline-client";

describe("chip pipeline client", () => {
  it("explains every status and every waiting state in the owner's words", () => {
    for (const status of [
      "queued",
      "number_requested",
      "number_ready",
      "instance_created",
      "pairing",
      "connected",
      "warming",
      "assigned",
      "failed",
      "cancelled",
    ] as const) {
      expect(CHIP_STATUS_LABELS[status]).toBeTruthy();
    }
    for (const waiting of [
      "salvy_approval_dispatch",
      "inventory_sync",
      "salvy_reconciliation",
      "scan_qr",
      "agent_required",
      "warmup_days",
    ]) {
      expect(WAITING_LABELS[waiting]).toBeTruthy();
    }
  });

  it("offers one next action per open step and none for finished chips", () => {
    expect(runActionLabel("queued")).toBe("Pedir número à Salvy");
    expect(runActionLabel("pairing")).toBe("Conferir conexão");
    expect(runActionLabel("connected")).toBe("Colocar no rodízio");
    expect(runActionLabel("assigned")).toBeNull();
    expect(runActionLabel("failed")).toBeNull();
    expect(runActionLabel("cancelled")).toBeNull();
  });

  it("translates Edge Function error codes, including the forbidden suffix", () => {
    const blocked = chipPipelineErrorMessage({ code: "chip_pipeline_provider_disabled" });
    expect(blocked).toContain("cartão da Salvy");
    expect(blocked).not.toContain("CHIP_PIPELINE_PROVIDER_ENABLED");
    expect(chipPipelineErrorMessage({ code: "chip_plan_rejected_forbidden" })).toContain(
      "orçamento",
    );
    expect(chipPipelineErrorMessage({ error: "forbidden" })).toContain("não autorizada");
    expect(chipPipelineErrorMessage({ message: "texto livre" })).toBe("texto livre");
    expect(chipPipelineErrorMessage(null, "fallback")).toBe("fallback");
  });

  it("formats cents as Brazilian currency", () => {
    expect(formatCentsBRL(9990).replace(/\s/g, " ")).toBe("R$ 99,90");
  });
});
