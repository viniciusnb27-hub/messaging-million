// Forward-fix: vídeo pelo WhatsApp para quem ativou pelo portal (cobertura por direito ativo).
import { beforeEach, describe, expect, it, vi } from "vitest";
import { readFileSync } from "node:fs";

vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  assertApprovedProviderSessionUrl: vi.fn((url: string) => url),
  createEmergencyConsultation: vi.fn(),
  getMedicalConfig: vi.fn(),
}));

import { issueWhatsAppVideoSession } from "../../supabase/functions/_shared/clinic-whatsapp-video-session.ts";

describe("vídeo pelo WhatsApp: motivo da negativa", () => {
  beforeEach(() => {
    vi.stubGlobal("Deno", {
      env: {
        get: (name: string) =>
          name === "EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED" ? "true" : undefined,
      },
    });
  });

  it("sem cobertura devolve o motivo e não tenta o caminho com CPF", async () => {
    const rpc = vi
      .fn()
      .mockResolvedValueOnce({ data: { outcome: "DENIED", reason: "NO_COVERAGE" }, error: null });
    const result = await issueWhatsAppVideoSession({
      service: { rpc },
      conversationId: "c1",
      idempotencyKey: "00000000-0000-4000-8000-000000000001",
      holderPhone: true,
    });
    expect(result).toEqual({ status: "DENIED", reason: "NO_COVERAGE", externalEffects: false });
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc.mock.calls[0][0]).toBe("eva_whatsapp_consulta_video_claim");
  });

  it("conta que não confere segue para o caminho com CPF como antes", async () => {
    const rpc = vi
      .fn()
      .mockResolvedValueOnce({ data: { outcome: "DENIED", reason: "NO_ACCOUNT" }, error: null })
      .mockResolvedValueOnce({ data: { outcome: "NEED_CPF" }, error: null });
    const result = await issueWhatsAppVideoSession({
      service: { rpc },
      conversationId: "c1",
      idempotencyKey: "00000000-0000-4000-8000-000000000001",
      holderPhone: true,
    });
    expect(result.status).toBe("NEED_CPF");
    expect(rpc.mock.calls[1][0]).toBe("eva_clinic_whatsapp_video_session_claim");
  });
});

describe("migration do claim por cobertura", () => {
  const sql = readFileSync(
    "supabase/migrations/20261031240200_eva_whatsapp_video_claim_cobertura.sql",
    "utf8",
  );
  it("usa o mesmo critério de cobertura do portal e nunca abre sem ele", () => {
    expect(sql).toContain("private.eva_clinic_received_pa_entitlement_ids");
    expect(sql).toContain("not v_bound and not exists");
    expect(sql).toContain("'NO_COVERAGE'");
    expect(sql).toContain("remaining_uses=remaining_uses-1");
  });
  it("não cria binding", () => {
    expect(sql).not.toMatch(/insert\s+into\s+public\.eva_clinic_provider_bindings/i);
  });
});
