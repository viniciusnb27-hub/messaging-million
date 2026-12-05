import { beforeEach, describe, expect, it, vi } from "vitest";

const rawRpc = vi.hoisted(() => vi.fn());
vi.mock("@/integrations/supabase/rpc", () => ({ rawRpc }));

import {
  fetchOnboardingStatus,
  ONBOARDING_STATES,
  onboardingNeedsAttention,
  onboardingStatusSchema,
  onboardingView,
  RPC_ONBOARDING_STATUS,
  SALE_AUDIT_STATE_VIEW,
} from "@/lib/eva/vender/onboarding-client";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const LEAD = "11111111-1111-4111-8111-111111111111";

const row = (over: Record<string, unknown> = {}) => ({
  enabled: true,
  state: "waiting_confirmation",
  empresaId: EMPRESA,
  leadId: LEAD,
  confirmationId: "22222222-2222-4222-8222-222222222222",
  sentAt: "2026-11-08T12:00:00Z",
  noReplyHours: 24,
  noReplyDeadlineAt: "2026-11-09T12:00:00Z",
  notifySupervisor: true,
  planChangeRequested: false,
  denied: false,
  alert: false,
  existingCharge: false,
  stepsCompleted: [],
  startedAt: null,
  completedAt: null,
  ...over,
});

describe("onboarding-client", () => {
  beforeEach(() => rawRpc.mockReset());

  it("chama a RPC com os parâmetros e devolve o estado validado", async () => {
    rawRpc.mockResolvedValue({ data: row({ state: "no_reply" }), error: null });
    const status = await fetchOnboardingStatus(EMPRESA, LEAD);
    expect(rawRpc).toHaveBeenCalledWith(RPC_ONBOARDING_STATUS, {
      p_empresa_id: EMPRESA,
      p_lead_id: LEAD,
    });
    expect(status.state).toBe("no_reply");
    expect(status.notifySupervisor).toBe(true);
    expect(onboardingNeedsAttention(status)).toBe(true);
  });

  it("aceita auditoria ausente (state nulo) sem texto de estado", () => {
    const status = onboardingStatusSchema.parse(row({ state: null, confirmationId: null }));
    expect(onboardingView(status)).toBeNull();
    expect(onboardingNeedsAttention(status)).toBe(false);
  });

  it("descarta passos nulos e mantém os nomes", () => {
    const parsed = onboardingStatusSchema.parse(row({ stepsCompleted: ["boas_vindas", null] }));
    expect(parsed.stepsCompleted).toEqual(["boas_vindas"]);
  });

  it("recusa estado desconhecido e resposta malformada", async () => {
    expect(onboardingStatusSchema.safeParse(row({ state: "outro" })).success).toBe(false);
    rawRpc.mockResolvedValue({ data: { state: "confirmed" }, error: null });
    await expect(fetchOnboardingStatus(EMPRESA, LEAD)).rejects.toThrow(/inesperada/);
  });

  it("propaga o erro do banco (sem acesso)", async () => {
    rawRpc.mockResolvedValue({ data: null, error: { message: "onboarding_sem_acesso" } });
    await expect(fetchOnboardingStatus(EMPRESA, LEAD)).rejects.toThrow("onboarding_sem_acesso");
  });

  it("todo estado do contrato tem texto; alerta e prazo vencido pedem ação", () => {
    for (const state of ONBOARDING_STATES) {
      expect(SALE_AUDIT_STATE_VIEW[state].label).not.toBe("");
    }
    const notRecognized = onboardingStatusSchema.parse(
      row({ state: "not_recognized", alert: true, existingCharge: true }),
    );
    expect(onboardingNeedsAttention(notRecognized)).toBe(true);
    expect(
      onboardingNeedsAttention(onboardingStatusSchema.parse(row({ state: "confirmed" }))),
    ).toBe(false);
  });
});
