export type EvaToneAudience = "mei" | "individual" | "b2b" | "health" | "unknown";
export type EvaToneStyle = "light" | "serious";

export interface EvaSegmentTone {
  audience: EvaToneAudience;
  style: EvaToneStyle;
  instruction: string;
}

const LIGHT_TONE_INSTRUCTION =
  "Use um tom leve, caloroso e direto. Use 'rs' com moderação, somente quando a pessoa estiver à vontade; nunca em reclamação, cobrança, cancelamento, sintoma ou nervosismo.";

const SERIOUS_TONE_INSTRUCTION = "Use um tom sério, acolhedor e objetivo. Não use humor nem 'rs'.";

const UNKNOWN_TONE_INSTRUCTION =
  "Use um tom acolhedor, direto e neutro. Não use humor nem 'rs' sem contexto suficiente.";

function normalizeSegment(segment: string | null | undefined): string {
  return (segment ?? "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .trim()
    .toLocaleLowerCase("pt-BR")
    .replace(/[\s-]+/g, "_");
}

/** Resolve a voice instruction from the lead's declared audience segment. */
export function resolveEvaSegmentTone(leadSegment: string | null | undefined): EvaSegmentTone {
  const segment = normalizeSegment(leadSegment);

  if (["mei", "mei_personal", "mei_team"].includes(segment)) {
    return { audience: "mei", style: "light", instruction: LIGHT_TONE_INSTRUCTION };
  }

  if (["pf", "pessoa_fisica", "b2c", "individual"].includes(segment)) {
    return {
      audience: "individual",
      style: "light",
      instruction: LIGHT_TONE_INSTRUCTION,
    };
  }

  if (
    ["b2b", "empresa", "small_business", "enterprise", "institutional", "partner"].includes(segment)
  ) {
    return { audience: "b2b", style: "serious", instruction: SERIOUS_TONE_INSTRUCTION };
  }

  if (["saude", "health", "healthcare", "saude_b2b", "healthcare_b2b"].includes(segment)) {
    return { audience: "health", style: "serious", instruction: SERIOUS_TONE_INSTRUCTION };
  }

  return {
    audience: "unknown",
    style: "serious",
    instruction: UNKNOWN_TONE_INSTRUCTION,
  };
}
