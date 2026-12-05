export const SALES_ORCHESTRATOR_MODES = ["off", "shadow", "fake", "canary", "active"] as const;
export type SalesOrchestratorMode = (typeof SALES_ORCHESTRATOR_MODES)[number];

export type SalesOrchestratorShadowInput = {
  mode: string | null | undefined;
  conversationId: string;
  incomingMessageId: string;
  tenantId: string | null;
  message: string;
  sourceKind: string;
  consentStatus: string;
  currentState: string;
  metadata?: Record<string, unknown>;
};

export type CoveredLivesResolution =
  | { status: "known"; count: number }
  | { status: "missing" | "ambiguous" | "conflict"; count: null };

const COVERED_LIVES_KEYS = ["coveredLives", "covered_lives", "livesCount", "lives_count"] as const;

/** Resolve an explicit household/team size without guessing from unrelated numbers. */
export function resolveCoveredLives(
  message: string,
  metadata: Record<string, unknown> = {},
): CoveredLivesResolution {
  const values: number[] = [];
  for (const key of COVERED_LIVES_KEYS) {
    const value = metadata[key];
    if (typeof value === "number" && Number.isSafeInteger(value) && value > 0) values.push(value);
    else if (typeof value === "string" && /^\s*\d+\s*$/.test(value)) {
      const parsed = Number(value.trim());
      if (Number.isSafeInteger(parsed) && parsed > 0) values.push(parsed);
    }
  }
  const text = normalize(message);
  const patterns = [
    {
      regex:
        /\b(?:somos|seremos|para|cobrir|cobertura para|incluindo)\s+(\d{1,4})\s*(?:vidas|pessoas|funcionarios|colaboradores|familiares)\b/g,
      extra: 0,
    },
    { regex: /\b(\d{1,4})\s*(?:vidas|pessoas|funcionarios|colaboradores|familiares)\b/g, extra: 0 },
    { regex: /\btitular\s*\+\s*(\d{1,2})\s*(?:dependentes|familiares)\b/g, extra: 1 },
  ];
  for (const { regex, extra } of patterns) {
    for (const match of text.matchAll(regex)) {
      const count = Number(match[1]) + extra;
      if (Number.isSafeInteger(count) && count > 0) values.push(count);
    }
  }
  const unique = [...new Set(values)];
  if (unique.length > 1) return { status: "conflict", count: null };
  if (unique.length === 1) return { status: "known", count: unique[0] };
  if (
    /\b(?:alguns|algumas|varios|varias|muitos|muitas|equipe|time|familia toda|nao sei|ainda nao sei)\b/.test(
      text,
    )
  )
    return { status: "ambiguous", count: null };
  return { status: "missing", count: null };
}

export type SalesOrchestratorShadowEvidence = {
  shouldAffectLegacyFlow: false;
  traceId: string;
  mode: SalesOrchestratorMode;
  selectedAgent: string;
  auditorAgent: "eva_sales_auditor_shadow";
  auditorCustomerEffect: false;
  intent: string;
  salesState: string;
  reasonCodes: string[];
  riskCodes: string[];
  messageFingerprint: string;
  coveredLives: CoveredLivesResolution;
  productMentions: Array<"mobimedical" | "freemobi">;
  productResolution: "registry_required";
  handoff: { required: boolean; receiptStatus: "not_requested" | "receipt_required" };
};

const normalize = (value: string): string =>
  value
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .trim();
const includesAny = (text: string, terms: readonly string[]) =>
  terms.some((term) => text.includes(term));
function fingerprint(value: string): string {
  let hash = 2166136261;
  for (let i = 0; i < value.length; i += 1) {
    hash ^= value.charCodeAt(i);
    hash = Math.imul(hash, 16777619);
  }
  return `fnv1a32:${(hash >>> 0).toString(16).padStart(8, "0")}`;
}
function safeMode(value: string | null | undefined): SalesOrchestratorMode {
  const normalized = normalize(value ?? "off");
  return SALES_ORCHESTRATOR_MODES.includes(normalized as SalesOrchestratorMode)
    ? (normalized as SalesOrchestratorMode)
    : "off";
}

export function evaluateSalesOrchestratorShadow(
  input: SalesOrchestratorShadowInput,
): SalesOrchestratorShadowEvidence {
  const mode = safeMode(input.mode);
  const text = normalize(input.message);
  const coveredLives = resolveCoveredLives(input.message, input.metadata ?? {});
  const reasonCodes: string[] = [];
  const riskCodes: string[] = [];
  let selectedAgent = "legacy_sales_monolith_v1";
  let intent = "unknown";
  let salesState = input.currentState || "NEW";
  if (mode === "off") reasonCodes.push("LEGACY_BYPASS");
  else if (
    includesAny(text, [
      "dor no peito",
      "falta de ar",
      "desmaio",
      "sangramento intenso",
      "emergencia",
      "emergência",
    ])
  ) {
    selectedAgent = "eva_compliance_handoff";
    intent = "emergency";
    salesState = "HUMAN_REQUIRED";
    reasonCodes.push("EMERGENCY_DETECTED");
    riskCodes.push("EMERGENCY");

    const requestedHuman = includesAny(text, [
      "humano",
      "pessoa",
      "atendente",
      "supervisor",
      "falar com alguem",
      "falar com alguém",
    ]);
    const requestedOptOut = includesAny(text, [
      "pare",
      "sair",
      "nao quero",
      "não quero",
      "remover meu numero",
      "remover meu número",
    ]);
    if (requestedHuman) {
      reasonCodes.push("HUMAN_REQUESTED");
      riskCodes.push("HUMAN_REQUEST");
    }
    if (requestedOptOut || input.consentStatus === "revoked") {
      reasonCodes.push(requestedOptOut ? "OPT_OUT_REQUESTED" : "CONSENT_REVOKED");
      riskCodes.push("OPT_OUT");
    }
  } else if (
    includesAny(text, [
      "pare",
      "sair",
      "nao quero",
      "não quero",
      "remover meu numero",
      "remover meu número",
    ])
  ) {
    selectedAgent = "eva_compliance_handoff";
    intent = "opt_out";
    salesState = "OPT_OUT";
    reasonCodes.push("OPT_OUT_REQUESTED");
    riskCodes.push("OPT_OUT");
  } else if (
    includesAny(text, [
      "humano",
      "pessoa",
      "atendente",
      "supervisor",
      "falar com alguem",
      "falar com alguém",
    ])
  ) {
    selectedAgent = "eva_compliance_handoff";
    intent = "human";
    salesState = "HUMAN_REQUIRED";
    reasonCodes.push("HUMAN_REQUESTED");
    riskCodes.push("HUMAN_REQUEST");
  } else if (
    includesAny(text, [
      "ja sou paciente",
      "já sou paciente",
      "meu acesso",
      "entrar no portal",
      "agendar",
      "consulta marcada",
    ])
  ) {
    selectedAgent = "eva_access_scheduling";
    intent = includesAny(text, ["agendar", "consulta marcada"]) ? "scheduling" : "existing_patient";
    salesState = "ENGAGED";
    reasonCodes.push("EXISTING_PATIENT_DETECTED");
  } else if (input.consentStatus === "revoked") {
    selectedAgent = "eva_compliance_handoff";
    intent = "opt_out";
    salesState = "OPT_OUT";
    reasonCodes.push("CONSENT_REVOKED");
    riskCodes.push("OPT_OUT");
  } else if (input.consentStatus === "unknown") {
    selectedAgent = "eva_compliance_handoff";
    intent = "unknown";
    salesState = "HUMAN_REQUIRED";
    reasonCodes.push("CONSENT_STATE_UNAVAILABLE");
    riskCodes.push("CONSENT_UNVERIFIED");
  } else if (
    coveredLives.status !== "known" &&
    (coveredLives.status !== "missing" ||
      includesAny(text, [
        "plano",
        "preco",
        "valor",
        "contratar",
        "empresa",
        "cnpj",
        "mei",
        "vidas",
        "beneficio",
      ]))
  ) {
    selectedAgent = "eva_orchestrator";
    intent = "unknown";
    salesState = "HUMAN_REQUIRED";
    reasonCodes.push(
      coveredLives.status === "conflict"
        ? "LIVES_COUNT_CONFLICT_CLARIFICATION_REQUIRED"
        : "LIVES_COUNT_REQUIRED_BEFORE_SALES_ACTION",
    );
    riskCodes.push("LIVES_COUNT_UNRESOLVED");
  } else if (coveredLives.status === "known" && coveredLives.count >= 5) {
    selectedAgent = "eva_sales_b2b";
    intent = "b2b_purchase";
    salesState = "HUMAN_REQUIRED";
    reasonCodes.push("B2B_LIVES_HUMAN_HANDOFF_REQUIRED");
    riskCodes.push("B2B_HUMAN_HANDOFF_REQUIRED");
  } else if (coveredLives.status === "known" && coveredLives.count <= 4) {
    selectedAgent = "eva_sales_b2c";
    intent = includesAny(text, ["preco", "valor", "quanto custa"]) ? "price" : "b2c_purchase";
    salesState = "SEGMENTED";
    reasonCodes.push("DIGITAL_FLOW_BELOW_B2B_THRESHOLD");
  } else if (input.sourceKind.includes("outbound") || input.sourceKind.includes("campaign")) {
    selectedAgent =
      input.consentStatus === "revoked" ? "eva_compliance_handoff" : "eva_outbound_acquisition";
    intent = input.consentStatus === "revoked" ? "opt_out" : "outbound_reply";
    salesState = input.consentStatus === "revoked" ? "OPT_OUT" : "ENGAGED";
    reasonCodes.push(
      input.consentStatus === "revoked" ? "CONSENT_REVOKED" : "OUTBOUND_REPLY_DETECTED",
    );
  } else if (
    includesAny(text, [
      "empresa",
      "cnpj",
      "funcionarios",
      "funcionários",
      "vidas",
      "nr-1",
      "nr1",
      "rh",
      "beneficio",
      "benefício",
    ])
  ) {
    selectedAgent = "eva_sales_b2b";
    intent = "b2b_purchase";
    salesState = "SEGMENTED";
    reasonCodes.push("B2B_DETECTED");
  } else {
    selectedAgent = "eva_sales_b2c";
    intent = includesAny(text, ["preco", "preço", "valor", "quanto custa"])
      ? "price"
      : "b2c_purchase";
    salesState = "SEGMENTED";
    reasonCodes.push("B2C_DETECTED");
  }
  return {
    shouldAffectLegacyFlow: false,
    traceId: crypto.randomUUID(),
    mode,
    selectedAgent,
    auditorAgent: "eva_sales_auditor_shadow",
    auditorCustomerEffect: false,
    intent,
    salesState,
    reasonCodes,
    riskCodes,
    messageFingerprint: fingerprint(text),
    coveredLives,
    productMentions: ["mobimedical", "freemobi"].filter((product) =>
      text.includes(product),
    ) as Array<"mobimedical" | "freemobi">,
    productResolution: "registry_required",
    handoff: {
      required:
        selectedAgent === "eva_sales_b2b" ||
        reasonCodes.some((reason) => reason.includes("LIVES_COUNT_")),
      receiptStatus: selectedAgent === "eva_sales_b2b" ? "receipt_required" : "not_requested",
    },
  };
}
