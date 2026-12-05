import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  assertApprovedProviderSessionUrl: vi.fn((url: string) => url),
  createEmergencyConsultation: vi.fn(),
  getMedicalConfig: vi.fn(),
}));

vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => mocks);

import {
  containsCpfShapedValue,
  extractCpfConfirmationFromInboundMessage,
  issueWhatsAppVideoSession,
  redactCpfCandidatesForModel,
  redactCpfCandidatesInHistory,
} from "../../supabase/functions/_shared/clinic-whatsapp-video-session.ts";

const claimedSession = {
  outcome: "CLAIMED",
  attemptId: "attempt-1",
  patientCpf: "52998224725",
  providerBaseUrl: "https://provider.example",
  providerAgentId: "agent-1",
};

function createService() {
  return {
    rpc: vi
      .fn()
      .mockResolvedValueOnce({ data: claimedSession, error: null })
      .mockResolvedValueOnce({ data: { status: "ACTIVE" }, error: null }),
  };
}

describe("WhatsApp video session patient return URL", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    const values: Record<string, string> = {
      EVA_CLINIC_EMERGENCY_RETURN_URL: "https://app.mobimedical.com.br/cliente/saude",
      EVA_CLINIC_PATIENT_ORIGIN: "https://app.mobimedical.com.br",
      EVA_PUBLIC_ORIGIN: "https://crm.yattatecnologia.com",
      EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED: "true",
    };
    vi.stubGlobal("Deno", { env: { get: (name: string) => values[name] } });
    mocks.getMedicalConfig.mockReturnValue({ base: "https://provider.example" });
    mocks.createEmergencyConsultation.mockResolvedValue({
      consultation_code: "consultation-1",
      magic_link: "https://provider.example/video/consultation-1",
    });
  });

  it("uses the patient portal return URL while the CRM remains a separate origin", async () => {
    const service = createService();
    const provider = {
      getMedicalConfig: mocks.getMedicalConfig,
      createEmergencyConsultation: mocks.createEmergencyConsultation,
      assertApprovedProviderSessionUrl: mocks.assertApprovedProviderSessionUrl,
    };

    const result = await issueWhatsAppVideoSession({
      service,
      conversationId: "conversation-1",
      idempotencyKey: "00000000-0000-4000-8000-000000000001",
      cpfConfirmation: "529.982.247-25",
      medicalToken: "provider-secret",
      provider,
    });

    expect(result).toMatchObject({ status: "ACTIVE", externalEffects: true });
    expect(mocks.createEmergencyConsultation).toHaveBeenCalledWith(
      {
        cpf: "52998224725",
        external_url: "https://app.mobimedical.com.br/cliente/saude",
      },
      { base: "https://provider.example" },
    );
    expect(service.rpc).toHaveBeenCalledWith("eva_clinic_whatsapp_video_session_claim", {
      p_conversation_id: "conversation-1",
      p_idempotency_key: "00000000-0000-4000-8000-000000000001",
      p_confirmed_cpf: "52998224725",
    });
  });

  it("fails closed before contacting the provider when only the CRM origin is available", async () => {
    const values: Record<string, string> = {
      EVA_CLINIC_EMERGENCY_RETURN_URL: "https://crm.yattatecnologia.com/cliente/saude",
      EVA_PUBLIC_ORIGIN: "https://crm.yattatecnologia.com",
      EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED: "true",
    };
    vi.stubGlobal("Deno", { env: { get: (name: string) => values[name] } });
    const service = createService();

    const result = await issueWhatsAppVideoSession({
      service,
      conversationId: "conversation-1",
      idempotencyKey: "00000000-0000-4000-8000-000000000002",
      medicalToken: "provider-secret",
    });

    expect(result).toEqual({ status: "UNKNOWN", externalEffects: false });
    expect(service.rpc).toHaveBeenLastCalledWith("eva_clinic_whatsapp_video_session_complete", {
      p_attempt_id: "attempt-1",
      p_status: "UNKNOWN",
      p_consultation_code: null,
      p_magic_link: null,
      p_safe_error: "clinic_return_not_ready",
    });
    expect(mocks.createEmergencyConsultation).not.toHaveBeenCalled();
  });

  it.each([undefined, "false", "TRUE"])(
    "does not claim an identity or call the provider when the runtime effect gate is %s",
    async (effectValue) => {
      const values: Record<string, string | undefined> = {
        EVA_CLINIC_EMERGENCY_RETURN_URL: "https://app.mobimedical.com.br/cliente/saude",
        EVA_CLINIC_PATIENT_ORIGIN: "https://app.mobimedical.com.br",
        EVA_PUBLIC_ORIGIN: "https://crm.yattatecnologia.com",
        EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED: effectValue,
      };
      vi.stubGlobal("Deno", { env: { get: (name: string) => values[name] } });
      const service = { rpc: vi.fn() };
      const provider = {
        getMedicalConfig: mocks.getMedicalConfig,
        createEmergencyConsultation: mocks.createEmergencyConsultation,
        assertApprovedProviderSessionUrl: mocks.assertApprovedProviderSessionUrl,
      };

      const result = await issueWhatsAppVideoSession({
        service,
        conversationId: "00000000-0000-4000-8000-000000000008",
        idempotencyKey: "00000000-0000-4000-8000-000000000009",
        cpfConfirmation: "52998224725",
        medicalToken: "provider-secret",
        provider,
      });

      expect(result).toEqual({ status: "DENIED", externalEffects: false });
      expect(service.rpc).not.toHaveBeenCalled();
      expect(provider.getMedicalConfig).not.toHaveBeenCalled();
      expect(provider.createEmergencyConsultation).not.toHaveBeenCalled();
    },
  );

  it("keeps the credential and CPF gates active after the provider effect gate opens", async () => {
    const service = { rpc: vi.fn() };
    const provider = {
      getMedicalConfig: mocks.getMedicalConfig,
      createEmergencyConsultation: mocks.createEmergencyConsultation,
      assertApprovedProviderSessionUrl: mocks.assertApprovedProviderSessionUrl,
    };

    const result = await issueWhatsAppVideoSession({
      service,
      conversationId: "00000000-0000-4000-8000-000000000010",
      idempotencyKey: "00000000-0000-4000-8000-000000000011",
      cpfConfirmation: "52998224725",
      medicalToken: null,
      provider,
    });

    expect(result).toEqual({ status: "DENIED", externalEffects: false });
    expect(service.rpc).not.toHaveBeenCalled();
    expect(provider.createEmergencyConsultation).not.toHaveBeenCalled();
  });
  it("asks for CPF on first request and does not invoke the provider", async () => {
    const service = {
      rpc: vi.fn().mockResolvedValue({ data: { outcome: "NEED_CPF" }, error: null }),
    };
    const provider = {
      getMedicalConfig: mocks.getMedicalConfig,
      createEmergencyConsultation: mocks.createEmergencyConsultation,
      assertApprovedProviderSessionUrl: mocks.assertApprovedProviderSessionUrl,
    };

    const result = await issueWhatsAppVideoSession({
      service,
      conversationId: "conversation-synthetic",
      idempotencyKey: "00000000-0000-4000-8000-000000000003",
      medicalToken: null,
      provider,
    });

    expect(result).toEqual({ status: "NEED_CPF", externalEffects: false });
    expect(service.rpc).toHaveBeenCalledWith("eva_clinic_whatsapp_video_session_claim", {
      p_conversation_id: "conversation-synthetic",
      p_idempotency_key: "00000000-0000-4000-8000-000000000003",
      p_confirmed_cpf: null,
    });
    expect(provider.createEmergencyConsultation).not.toHaveBeenCalled();
  });

  it("reuses only the same verified job receipt without creating another consultation", async () => {
    const service = {
      rpc: vi.fn().mockResolvedValue({
        data: { outcome: "ACTIVE", sessionUrl: "https://provider.example/video/consultation-1" },
        error: null,
      }),
    };
    const provider = {
      getMedicalConfig: mocks.getMedicalConfig,
      createEmergencyConsultation: mocks.createEmergencyConsultation,
      assertApprovedProviderSessionUrl: mocks.assertApprovedProviderSessionUrl,
    };

    const result = await issueWhatsAppVideoSession({
      service,
      conversationId: "00000000-0000-4000-8000-000000000004",
      idempotencyKey: "00000000-0000-4000-8000-000000000005",
      cpfConfirmation: "52998224725",
      medicalToken: "provider-secret",
      provider,
    });

    expect(result).toEqual({
      status: "ACTIVE",
      sessionUrl: "https://provider.example/video/consultation-1",
      reused: true,
      externalEffects: false,
    });
    expect(provider.createEmergencyConsultation).not.toHaveBeenCalled();
  });

  it("does not call verification or provider with CPF present but provider credential unavailable", async () => {
    const service = { rpc: vi.fn() };
    const provider = {
      getMedicalConfig: mocks.getMedicalConfig,
      createEmergencyConsultation: mocks.createEmergencyConsultation,
      assertApprovedProviderSessionUrl: mocks.assertApprovedProviderSessionUrl,
    };

    const result = await issueWhatsAppVideoSession({
      service,
      conversationId: "00000000-0000-4000-8000-000000000006",
      idempotencyKey: "00000000-0000-4000-8000-000000000007",
      cpfConfirmation: "52998224725",
      medicalToken: null,
      provider,
    });

    expect(result).toEqual({ status: "DENIED", externalEffects: false });
    expect(service.rpc).not.toHaveBeenCalled();
    expect(provider.createEmergencyConsultation).not.toHaveBeenCalled();
  });

  it("extracts exactly one CPF-shaped value only from the current inbound text", () => {
    expect(extractCpfConfirmationFromInboundMessage("Confirmo: 529.982.247-25")).toBe(
      "52998224725",
    );
    expect(extractCpfConfirmationFromInboundMessage("52998224725 e 11144477735")).toBeNull();
    expect(containsCpfShapedValue("52998224725 e 11144477735")).toBe(true);
    expect(redactCpfCandidatesForModel("52998224725 e 11144477735")).toBe(
      "[CPF OMITIDO PARA CONFERÊNCIA SEGURA] e [CPF OMITIDO PARA CONFERÊNCIA SEGURA]",
    );
    expect(extractCpfConfirmationFromInboundMessage("5511999999999")).toBeNull();
    expect(extractCpfConfirmationFromInboundMessage("x".repeat(513))).toBeNull();
    expect(redactCpfCandidatesForModel("Confirmo: 529.982.247-25")).toBe(
      "Confirmo: [CPF OMITIDO PARA CONFERÊNCIA SEGURA]",
    );
  });

  it("preserves ordinary dates, amounts and phone numbers while masking standalone CPF candidates", () => {
    const phone = "+55 11 99999-9999";
    expect(containsCpfShapedValue(`Telefone ${phone}`)).toBe(false);
    expect(extractCpfConfirmationFromInboundMessage(`Telefone ${phone}`)).toBeNull();
    expect(redactCpfCandidatesForModel(`Telefone ${phone}; data 2026-10-14; valor R$ 99,90.`)).toBe(
      `Telefone ${phone}; data 2026-10-14; valor R$ 99,90.`,
    );
    expect(redactCpfCandidatesForModel("CPF 529.982.247-25; pedido 12345.")).toBe(
      "CPF [CPF OMITIDO PARA CONFERÊNCIA SEGURA]; pedido 12345.",
    );
  });

  it("redacts an earlier CPF when the current turn only asks to confirm it", () => {
    const history = redactCpfCandidatesInHistory([
      { role: "user", content: "Meu CPF é 529.982.247-25" },
      { role: "assistant", content: "Confirme o CPF cadastrado para continuar." },
      { role: "user", content: "Confirmei, quero prosseguir." },
    ]);

    expect(history.map((message) => message.content).join(" ")).not.toContain("529.982.247-25");
    expect(history[0].content).toBe("Meu CPF é [CPF OMITIDO PARA CONFERÊNCIA SEGURA]");
    expect(history[2].content).toBe("Confirmei, quero prosseguir.");
  });
});
