import type { EvaIntegrationsReadinessSummary } from "@/lib/eva/v11/read-models";

type VoiceReadiness = EvaIntegrationsReadinessSummary["voice"];

export type VoiceIntegrationReadinessLine = {
  label: string;
  value: string;
};

/**
 * Presentation-only projection of the protected Integration Registry read
 * model. It deliberately exposes no credential value and does not derive an
 * activation state from a configured secret.
 */
export function voiceIntegrationReadinessLines(
  voice: VoiceReadiness,
): VoiceIntegrationReadinessLine[] {
  const operational = voice.lastOutcome === "succeeded";
  return [
    {
      label: "Credencial no cofre",
      value: voice.credentialConfigured ? "Presente; valor protegido" : "Não configurada",
    },
    {
      label: "Adapter server-side",
      value: voice.adapterImplemented ? "Publicado" : "Não publicado",
    },
    { label: "Modelo previsto", value: voice.providerModel },
    {
      label: "Provider operacional",
      value: operational ? "Comprovado por recibo real" : "Aguardando recibo real",
    },
    {
      label: "Caminho de entrada",
      value: voice.inboundPath === "governed_canary" ? "Canário governado" : "Indisponível",
    },
    {
      label: "Transcrição real",
      value: operational ? "Comprovada" : "Ainda não comprovada",
    },
    {
      label: "Rede externa nova",
      value: voice.providerNetworkAllowed ? "Autorizada" : "Bloqueada",
    },
    { label: "Limite do áudio", value: `${Math.round(voice.maxBytes / 1024 / 1024)} MiB` },
    { label: "Formatos permitidos", value: `${voice.allowedMimeTypes.length} MIME types` },
    {
      label: "Canário inbound",
      value: canaryStateLabel(voice.canaryState),
    },
    { label: "Último resultado", value: outcomeLabel(voice.lastOutcome) },
    { label: "Último recibo", value: voice.lastOutcomeAt ? "Registrado" : "Nenhum registrado" },
    { label: "Retenção / LGPD", value: voice.retentionApproved ? "Aprovada" : "Pendente" },
  ];
}

export function voiceIntegrationPosture(voice: VoiceReadiness) {
  if (voice.lastOutcome === "succeeded") return "Operacional comprovada";
  if (voice.canaryState === "armed") return "Canário aguardando áudio";
  return voice.credentialConfigured ? "Aguardando recibo real" : "Configuração pendente";
}

function canaryStateLabel(state: VoiceReadiness["canaryState"]) {
  return {
    unknown: "Status ainda indisponível",
    unarmed: "Não armado",
    armed: "Armado para um áudio",
    consumed: "Consumido",
    expired: "Expirado",
  }[state];
}

function outcomeLabel(outcome: VoiceReadiness["lastOutcome"]) {
  return {
    unknown: "Ainda indisponível",
    none: "Nenhum áudio recebido",
    captured: "Áudio recebido; aguardando processamento",
    processing: "Em processamento",
    succeeded: "Transcrição concluída",
    failed: "Falhou; verificar recibo técnico",
    skipped: "Não elegível para transcrição",
  }[outcome];
}
