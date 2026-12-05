import {
  AgentDefinitionSchema,
  type AgentDefinition,
  type AgentId,
} from "../../lib/orchestrator/types";

const definitions: AgentDefinition[] = [
  {
    id: "eva_reception_router",
    name: "EVA Recepção e Roteamento",
    version: "2026.08.16.1",
    owner: "Terra",
    active: true,
    mission:
      "Receber, identificar intenção e segmento, pedir apenas um esclarecimento quando necessário e encaminhar para o especialista correto.",
    allowedIntents: ["information", "identity_dedup", "unknown"],
    allowedTools: [
      "knowledge.source.read.fake",
      "identity.lookup.fake",
      "crm.lead.upsert.fake",
      "trace.write.fake",
    ],
    excludedCapabilities: [
      "diagnosticar",
      "prescrever",
      "alterar preço",
      "conceder desconto",
      "executar envio real",
      "executar ferramenta clínica real",
    ],
    fallbackAgent: "legacy_specialist",
    maxHops: 3,
  },
  {
    id: "eva_b2c_sales",
    name: "EVA B2C",
    version: "2026.08.16.1",
    owner: "Luna",
    active: true,
    mission:
      "Orientar pessoas e famílias sobre planos, Psicologia, Nutrição, pronto atendimento, cadastro e próximo passo B2C com fonte vigente.",
    allowedIntents: [
      "information",
      "price",
      "plan",
      "psychology",
      "nutrition",
      "medical_care",
      "trial",
      "checkout",
      "identity_dedup",
      "metric_query",
      "open_invoice",
    ],
    allowedTools: [
      "knowledge.source.read.fake",
      "knowledge.price.read.fake",
      "identity.lookup.fake",
      "crm.lead.upsert.fake",
      "sales.trial.activate.fake",
      "sales.checkout.create.fake",
      "finance.open_invoice.read.fake",
      "handoff.request.fake",
      "trace.write.fake",
    ],
    excludedCapabilities: [
      "prometer atestado ou receita",
      "afirmar Psicologia 24/7",
      "inventar preço de Nutrição",
      "usar preço institucional no B2C",
      "conceder desconto",
      "executar envio real",
    ],
    fallbackAgent: "eva_compliance_handoff",
    maxHops: 3,
  },
  {
    id: "eva_b2b_sales",
    name: "EVA B2B, Enterprise e Institucional",
    version: "2026.08.16.1",
    owner: "Luna",
    active: true,
    mission:
      "Qualificar MEI com equipe, pequenas empresas, enterprise, instituições e parceiros, preservando diagnóstico e aprovação humana para propostas complexas.",
    allowedIntents: ["b2b", "institutional", "partner", "nr1", "campaign_analysis"],
    allowedTools: [
      "knowledge.source.read.fake",
      "knowledge.price.read.fake",
      "identity.lookup.fake",
      "crm.lead.upsert.fake",
      "crm.opportunity.create.fake",
      "handoff.request.fake",
      "supervision.approval.request.fake",
      "trace.write.fake",
    ],
    excludedCapabilities: [
      "oferecer white label",
      "prometer integração pública sem prova",
      "usar preço B2C como proposta institucional",
      "garantir conformidade NR-1",
      "fechar contrato complexo autonomamente",
      "executar envio real",
    ],
    fallbackAgent: "eva_compliance_handoff",
    maxHops: 3,
  },
  {
    id: "eva_access_scheduling",
    name: "EVA Acesso e Agendamento",
    version: "2026.08.16.1",
    owner: "Terra",
    active: true,
    mission:
      "Conduzir acesso e agendamento administrativo com confirmação explícita, catálogo e ferramentas fake-only no M0.",
    allowedIntents: [
      "access",
      "scheduling",
      "medical_care",
      "standalone_consultation",
      "open_invoice",
    ],
    allowedTools: [
      "knowledge.source.read.fake",
      "identity.lookup.fake",
      "clinic.catalog.read.fake",
      "clinic.appointment.create.fake",
      "finance.open_invoice.read.fake",
      "handoff.request.fake",
      "trace.write.fake",
    ],
    excludedCapabilities: [
      "diagnosticar",
      "prescrever",
      "criar consulta sem confirmação",
      "marcar pagamento como pago pela fala do usuário",
      "exibir prontuário",
      "usar ferramenta clínica real",
    ],
    fallbackAgent: "eva_compliance_handoff",
    maxHops: 3,
  },
  {
    id: "eva_compliance_handoff",
    name: "EVA Compliance e Handoff",
    version: "2026.08.16.1",
    owner: "Sol",
    active: true,
    mission:
      "Aplicar emergência, privacidade, opt-out, humano, limites clínicos, aprovação e bloqueios com precedência sobre negócio e velocidade.",
    allowedIntents: [
      "human",
      "opt_out",
      "emergency",
      "discount",
      "seller_onboarding",
      "campaign_execution",
      "sensitive_marketing",
      "clinical_detail",
      "medical_care",
      "trial",
      "standalone_consultation",
      "checkout",
      "open_invoice",
    ],
    allowedTools: [
      "knowledge.source.read.fake",
      "consent.suppress.fake",
      "handoff.request.fake",
      "supervision.approval.request.fake",
      "incident.create.fake",
      "trace.write.fake",
    ],
    excludedCapabilities: [
      "diagnosticar",
      "prescrever",
      "alterar flags financeiras",
      "aprovar desconto",
      "enviar campanha",
      "persistir detalhes clínicos no CRM",
      "executar efeito real",
    ],
    fallbackAgent: "legacy_specialist",
    maxHops: 3,
  },
  {
    id: "legacy_specialist",
    name: "Especialista legado encapsulado",
    version: "legacy-current",
    owner: "Terra",
    active: true,
    mission:
      "Preservar compatibilidade quando o modo estiver off ou quando o M0 ainda não possuir rota segura, sem receber novas ferramentas do orquestrador.",
    allowedIntents: [
      "information",
      "price",
      "plan",
      "psychology",
      "nutrition",
      "medical_care",
      "scheduling",
      "access",
      "trial",
      "standalone_consultation",
      "checkout",
      "open_invoice",
      "b2b",
      "institutional",
      "partner",
      "human",
      "opt_out",
      "emergency",
      "discount",
      "seller_onboarding",
      "brand",
      "campaign_execution",
      "sensitive_marketing",
      "identity_dedup",
      "nr1",
      "metric_query",
      "campaign_analysis",
      "clinical_detail",
      "unknown",
    ],
    allowedTools: ["trace.write.fake"],
    excludedCapabilities: [
      "receber ferramenta nova pelo M0",
      "executar em fake como provider real",
      "contornar policies determinísticas",
    ],
    maxHops: 0,
  },
];

export const AGENT_REGISTRY: readonly AgentDefinition[] = definitions.map((definition) =>
  AgentDefinitionSchema.parse(definition),
);

export const validateAgentRegistry = (
  registry: readonly AgentDefinition[] = AGENT_REGISTRY,
): void => {
  const ids = registry.map((definition) => definition.id);
  if (new Set(ids).size !== ids.length) {
    throw new Error("orchestrator_agent_registry_duplicate_id");
  }

  for (const definition of registry) {
    AgentDefinitionSchema.parse(definition);
    if (definition.fallbackAgent && !ids.includes(definition.fallbackAgent)) {
      throw new Error(`orchestrator_agent_registry_missing_fallback:${definition.id}`);
    }
  }

  for (const required of [
    "eva_reception_router",
    "eva_b2c_sales",
    "eva_b2b_sales",
    "eva_access_scheduling",
    "eva_compliance_handoff",
    "legacy_specialist",
  ] satisfies AgentId[]) {
    if (!ids.includes(required)) throw new Error(`orchestrator_agent_registry_missing:${required}`);
  }
};

export const getAgentDefinition = (
  agentId: AgentId,
  registry: readonly AgentDefinition[] = AGENT_REGISTRY,
): AgentDefinition => {
  const definition = registry.find((candidate) => candidate.id === agentId);
  if (!definition || !definition.active) {
    throw new Error(`orchestrator_agent_unavailable:${agentId}`);
  }
  return definition;
};
