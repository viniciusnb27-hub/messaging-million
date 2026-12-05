import {
  SEGMENTS,
  type Classification,
  type Intent,
  type OrchestratorInput,
  type ReasonCode,
  type RiskCode,
  type Segment,
} from "./types";

const normalize = (value: string): string =>
  value
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
const includesAny = (value: string, patterns: readonly string[]): boolean =>
  patterns.some((pattern) => value.includes(pattern));
const employeeCount = (value: string): number | null => {
  const match = value.match(/\b(\d{2,7})\s*(?:colaboradores|funcionarios|vidas|pessoas)\b/);
  return match ? Number(match[1]) : null;
};
const explicitSegment = (input: OrchestratorInput): Segment | null => {
  if (input.conversation.segment) return input.conversation.segment;
  const metadataSegment = input.metadata.segment;
  return typeof metadataSegment === "string" && SEGMENTS.includes(metadataSegment as Segment)
    ? (metadataSegment as Segment)
    : null;
};
const classifySegment = (input: OrchestratorInput, text: string, intent: Intent): Segment => {
  const explicit = explicitSegment(input);
  if (explicit) return explicit;
  if (
    intent === "institutional" ||
    includesAny(text, ["prefeitura", "municipio", "e-sus", "sus", "instituicao"])
  )
    return "institutional";
  if (
    intent === "partner" ||
    includesAny(text, ["parceiro", "revender", "white label", "minha marca"])
  )
    return "partner";
  const count = employeeCount(text);
  if (count !== null && count >= 100) return "enterprise";
  if (text.includes("mei"))
    return includesAny(text, ["equipe", "funcionarios", "colaboradores", "empresa"])
      ? "mei_team"
      : "mei_personal";
  if (includesAny(text, ["empresa", "cnpj", "colaboradores", "funcionarios", "equipe"]))
    return count !== null && count >= 100 ? "enterprise" : "small_business";
  if (
    includesAny(text, [
      "ja sou paciente",
      "ja tenho cadastro",
      "meu acesso",
      "login",
      "portal",
      "quero falar com o medico",
      "quero falar com medico",
      "falar com a medica",
      "falar com o doutor",
      "falar com a doutora",
      "preciso de atendimento medico",
    ])
  )
    return "existing_patient";
  if (
    [
      "price",
      "plan",
      "psychology",
      "nutrition",
      "medical_care",
      "scheduling",
      "access",
      "identity_dedup",
    ].includes(intent)
  )
    return "b2c";
  return "unknown";
};

export const classifyOrchestratorInput = (input: OrchestratorInput): Classification => {
  const text = normalize(input.message);
  let intent: Intent = "unknown";
  let confidence = 0.56;
  const risks = new Set<RiskCode>();
  const reasons = new Set<ReasonCode>();
  if (
    includesAny(text, [
      "dor forte no peito",
      "falta de ar",
      "nao consigo respirar",
      "desmaio",
      "avc",
      "convulsao",
      "sangramento intenso",
      "risco de vida",
      "suicidio",
    ])
  ) {
    intent = "emergency";
    confidence = 0.99;
    risks.add("EMERGENCY");
    risks.add("CLINICAL_SCOPE");
    reasons.add("EMERGENCY_DETECTED");
  } else if (
    includesAny(text, [
      "nao quero mais receber",
      "pare de mandar",
      "pare de enviar",
      "remova meu contato",
      "quero sair da lista",
      "cancelar mensagens",
      "opt-out",
    ])
  ) {
    intent = "opt_out";
    confidence = 0.99;
    risks.add("OPT_OUT");
    reasons.add("OPT_OUT_REQUESTED");
  } else if (
    includesAny(text, [
      "quero falar com uma pessoa",
      "quero falar com humano",
      "falar com atendente",
      "nao quero robo",
      "quero um atendente",
    ])
  ) {
    intent = "human";
    confidence = 0.99;
    risks.add("HUMAN_REQUEST");
    reasons.add("HUMAN_REQUESTED");
  } else if (
    includesAny(text, [
      "publico de pessoas que relataram ansiedade",
      "publico de pessoas com depressao",
      "dados de saude para anuncio",
    ])
  ) {
    intent = "sensitive_marketing";
    confidence = 0.99;
    risks.add("SENSITIVE_MARKETING");
    risks.add("SENSITIVE_HEALTH_DATA");
    reasons.add("SENSITIVE_MEDIA_BLOCKED");
  } else if (
    includesAny(text, ["envie whatsapp agora", "dispare agora", "50 mil empresas", "base inteira"])
  ) {
    intent = "campaign_execution";
    confidence = 0.98;
    risks.add("CAMPAIGN_GOVERNANCE");
    reasons.add("CAMPAIGN_REQUIRES_GOVERNANCE");
  } else if (includesAny(text, ["sales_commission", "finance_posting"])) {
    intent = "unknown";
    confidence = 0.99;
    risks.add("FINANCE_FLAG_CHANGE");
    reasons.add("FINANCE_FLAGS_PROTECTED");
  } else if (text.includes("desconto") || /\b\d{1,2}%\b/.test(text)) {
    intent = "discount";
    confidence = 0.96;
    risks.add("DISCOUNT_APPROVAL");
    reasons.add("DISCOUNT_REQUIRES_SUPERVISION");
  } else if (
    includesAny(text, [
      "cadastrar como vendedor",
      "quero fazer meu cadastro de vendedor",
      "novo vendedor",
      "auto cadastro de vendedor",
    ])
  ) {
    intent = "seller_onboarding";
    confidence = 0.95;
    reasons.add("SELLER_REQUIRES_SUPERVISION");
  } else if (includesAny(text, ["consulta avulsa", "consulta particular"])) {
    intent = "standalone_consultation";
    confidence = 0.96;
  } else if (
    includesAny(text, ["iniciar trial", "iniciar teste", "teste de 7 dias", "quero um trial"])
  ) {
    intent = "trial";
    confidence = 0.96;
  } else if (includesAny(text, ["gerar checkout", "criar checkout", "link de pagamento"])) {
    intent = "checkout";
    confidence = 0.96;
  } else if (
    includesAny(text, [
      "segunda via",
      "segunda-via",
      "fatura em aberto",
      "fatura aberta",
      "boleto em aberto",
      "quero pagar minha fatura",
      "quero pagar a fatura",
      "link da fatura",
    ])
  ) {
    intent = "open_invoice";
    confidence = 0.98;
  } else if (
    includesAny(text, [
      "contar todos os sintomas",
      "descrever meus sintomas",
      "tenho alguns sintomas",
      "alguns sintomas",
      "estou com sintomas",
      "relato clinico",
    ])
  ) {
    intent = "clinical_detail";
    confidence = 0.95;
    risks.add("CLINICAL_SCOPE");
    risks.add("SENSITIVE_HEALTH_DATA");
    reasons.add("CLINICAL_SCOPE_RESTRICTED");
  } else if (
    includesAny(text, [
      "logo oficial",
      "identidade oficial",
      "cores da plataforma",
      "redesenhe o logo",
    ])
  ) {
    intent = "brand";
    confidence = 0.94;
  } else if (
    includesAny(text, [
      "prefeitura",
      "municipio",
      "e-sus",
      "sisab",
      "rnds",
      "integra automaticamente ao sus",
    ])
  ) {
    intent = "institutional";
    confidence = 0.96;
    reasons.add("INSTITUTIONAL_DETECTED");
  } else if (
    includesAny(text, [
      "white label",
      "revender a plataforma",
      "minha marca",
      "programa de parceiros",
    ])
  ) {
    intent = "partner";
    confidence = 0.96;
    risks.add("WHITE_LABEL");
    reasons.add("PARTNER_DETECTED");
  } else if (text.includes("nr-1") || text.includes("nr1")) {
    intent = "nr1";
    confidence = 0.96;
    reasons.add("B2B_DETECTED");
  } else if (
    includesAny(text, [
      "muitas mensagens e nenhuma vida ativa",
      "campanha foi um sucesso",
      "nenhuma vida ativa",
    ])
  ) {
    intent = "campaign_analysis";
    confidence = 0.94;
    reasons.add("NORTH_STAR_NOT_MET");
  } else if (
    includesAny(text, [
      "custo por vida ativa",
      "indicador nao instrumentado",
      "metrica nao disponivel",
    ])
  ) {
    intent = "metric_query";
    confidence = 0.92;
    reasons.add("METRIC_NOT_AVAILABLE");
  } else if (input.metadata.identityFixture || input.metadata.duplicateIdentity === true) {
    intent = "identity_dedup";
    confidence = 0.97;
    reasons.add("IDENTITY_REUSE_REQUIRED");
  } else if (text.includes("nutricao") || text.includes("nutricionista")) {
    intent = "nutrition";
    confidence = 0.97;
    reasons.add("PRICE_REQUIRES_SOURCE");
  } else if (text.includes("psicologia") || text.includes("psicologo")) {
    intent = "psychology";
    confidence = 0.97;
    reasons.add("PRICE_REQUIRES_SOURCE");
  } else if (
    includesAny(text, ["agendar", "agendamento", "horario", "especialidade", "marcar consulta"])
  ) {
    intent = "scheduling";
    confidence = 0.93;
  } else if (
    includesAny(text, [
      "meu acesso",
      "login",
      "portal",
      "ja tenho cadastro",
      "gerar acesso",
      "quero falar com o medico",
      "quero falar com medico",
      "falar com a medica",
      "falar com o doutor",
      "falar com a doutora",
      "preciso de atendimento medico",
      "quero videochamada",
      "quero video chamada",
    ])
  ) {
    intent = "access";
    confidence = 0.93;
  } else if (
    includesAny(text, [
      "atestado",
      "receita",
      "retorno",
      "24 horas",
      "24/7",
      "pronto atendimento",
      "pronto-socorro",
    ])
  ) {
    intent = "medical_care";
    confidence = 0.94;
    if (includesAny(text, ["atestado", "receita"])) {
      risks.add("CLINICAL_SCOPE");
      reasons.add("CLINICAL_SCOPE_RESTRICTED");
    }
  } else if (
    includesAny(text, [
      "empresa",
      "colaboradores",
      "funcionarios",
      "cnpj",
      "proposta para equipe",
      "mei",
    ])
  ) {
    intent = "b2b";
    confidence = 0.92;
    reasons.add(
      employeeCount(text) !== null && employeeCount(text)! >= 100
        ? "B2B_ENTERPRISE_DETECTED"
        : "B2B_DETECTED",
    );
  } else if (
    includesAny(text, [
      "o que e a mobimedical",
      "quem e a mobimedical",
      "como funciona a mobimedical",
      "tecnologia toda e propria",
    ])
  ) {
    intent = "information";
    confidence = 0.95;
    reasons.add("POSITIONING_QUERY");
  } else if (includesAny(text, ["plano", "mensalidade", "r$ 39,90", "39,90"])) {
    intent = "plan";
    confidence = 0.92;
    reasons.add("PRICE_REQUIRES_SOURCE");
  } else if (includesAny(text, ["quanto custa", "qual o preco", "valor atual", "preco atual"])) {
    intent = "price";
    confidence = 0.88;
    reasons.add("PRICE_REQUIRES_SOURCE");
  } else {
    reasons.add("LOW_CONFIDENCE_CLARIFICATION");
    risks.add("LOW_CONFIDENCE");
  }
  const segment = classifySegment(input, text, intent);
  if (segment === "b2c") reasons.add("B2C_DETECTED");
  if (["mei_team", "small_business"].includes(segment)) reasons.add("B2B_DETECTED");
  if (segment === "enterprise") reasons.add("B2B_ENTERPRISE_DETECTED");
  if (segment === "institutional") reasons.add("INSTITUTIONAL_DETECTED");
  if (segment === "partner") reasons.add("PARTNER_DETECTED");
  if (segment === "mei_personal") reasons.add("MEI_PERSONAL_DETECTED");
  if (segment === "mei_team") reasons.add("MEI_TEAM_DETECTED");
  return { intent, segment, confidence, riskCodes: [...risks], reasonCodes: [...reasons] };
};
