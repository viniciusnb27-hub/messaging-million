import { describe, expect, it } from "vitest";
import {
  voiceIntegrationPosture,
  voiceIntegrationReadinessLines,
} from "@/lib/eva/v11/voice-integration-readiness";

const baseVoice = {
  state: "waiting_for_receipt" as const,
  providerMode: "elevenlabs_central" as const,
  providerModel: "scribe_v2" as const,
  adapterImplemented: true as const,
  featureFlagEnabled: true,
  credentialConfigured: true,
  credentialValidated: false,
  providerNetworkAllowed: false as const,
  realTranscriptionAllowed: false as const,
  inboundPath: "governed_canary" as const,
  canaryState: "unarmed" as const,
  lastOutcome: "none" as const,
  lastOutcomeAt: null,
  maxBytes: 20 * 1024 * 1024,
  allowedMimeTypes: ["audio/ogg", "audio/mpeg"],
  retentionApproved: false,
};

describe("ElevenLabs integration readiness presentation", () => {
  it("does not claim an operational provider merely because its credential is present", () => {
    const lines = voiceIntegrationReadinessLines(baseVoice);

    expect(voiceIntegrationPosture(baseVoice)).toBe("Aguardando recibo real");
    expect(lines).toContainEqual({
      label: "Credencial no cofre",
      value: "Presente; valor protegido",
    });
    expect(lines).toContainEqual({
      label: "Provider operacional",
      value: "Aguardando recibo real",
    });
    expect(lines).toContainEqual({ label: "Transcrição real", value: "Ainda não comprovada" });
    expect(lines).toContainEqual({ label: "Rede externa nova", value: "Bloqueada" });
    expect(JSON.stringify(lines)).not.toContain("ELEVENLABS_API_KEY");
  });

  it("shows operational only after a succeeded receipt", () => {
    const voice = {
      ...baseVoice,
      lastOutcome: "succeeded" as const,
      lastOutcomeAt: "2026-08-29T12:00:00Z",
    };

    expect(voiceIntegrationPosture(voice)).toBe("Operacional comprovada");
    expect(voiceIntegrationReadinessLines(voice)).toContainEqual({
      label: "Provider operacional",
      value: "Comprovado por recibo real",
    });
    expect(voiceIntegrationReadinessLines(voice)).toContainEqual({
      label: "Último recibo",
      value: "Registrado",
    });
  });

  it("does not turn a missing credential into activation", () => {
    const voice = { ...baseVoice, featureFlagEnabled: false, credentialConfigured: false };

    expect(voiceIntegrationPosture(voice)).toBe("Configuração pendente");
    expect(voiceIntegrationReadinessLines(voice)).toContainEqual({
      label: "Credencial no cofre",
      value: "Não configurada",
    });
  });
});
