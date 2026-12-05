import type {
  OrchestrationDecision,
  OrchestratorInput,
  SpecialistResponse,
  ToolActionRequest,
  ToolName,
  ToolRisk,
} from "./types";

const normalize = (value: string): string =>
  value
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLowerCase();
const toolRisk = (tool: ToolName): ToolRisk =>
  [
    "knowledge.source.read.fake",
    "knowledge.price.read.fake",
    "identity.lookup.fake",
    "clinic.catalog.read.fake",
  ].includes(tool)
    ? "read"
    : ["clinic.appointment.create.fake", "incident.create.fake"].includes(tool)
      ? "sensitive"
      : "write";
const toolInput = (
  tool: ToolName,
  input: OrchestratorInput,
  decision: OrchestrationDecision,
): Record<string, unknown> => {
  switch (tool) {
    case "knowledge.source.read.fake":
    case "knowledge.price.read.fake":
      return {
        intent: decision.intent,
        segment: decision.segment,
        sourceRefs: decision.sourceRefs,
      };
    case "identity.lookup.fake":
      return {
        conversationId: input.conversationId,
        fixture: input.metadata.identityFixture ?? null,
      };
    case "crm.lead.upsert.fake":
      return {
        conversationId: input.conversationId,
        tenantId: input.tenantId,
        identityOutcome: input.metadata.identityFixture ? "updated_existing" : "created",
      };
    case "crm.opportunity.create.fake":
      return {
        conversationId: input.conversationId,
        tenantId: input.tenantId,
        segment: decision.segment,
      };
    case "consent.suppress.fake":
      return {
        conversationId: input.conversationId,
        channel: input.channel,
        scope: "global_proactive",
      };
    case "handoff.request.fake":
      return {
        conversationId: input.conversationId,
        reasonCodes: decision.reasonCodes,
        targetQueue:
          decision.segment === "institutional"
            ? "institutional"
            : decision.segment === "enterprise"
              ? "commercial_b2b"
              : "human_support",
      };
    case "clinic.catalog.read.fake":
      return { conversationId: input.conversationId, operation: "availability" };
    case "clinic.appointment.create.fake":
      return {
        conversationId: input.conversationId,
        userConfirmed: input.metadata.userConfirmed === true,
      };
    case "finance.open_invoice.read.fake":
      return {
        conversationId: input.conversationId,
        tenantId: input.tenantId,
        phone: input.metadata.phone ?? input.metadata.contactPhone ?? null,
        operation: "read_open_invoice_reuse_url",
        createCharge: false,
      };
    case "sales.trial.activate.fake":
      return {
        conversationId: input.conversationId,
        offerRefs: decision.sourceRefs,
        userConfirmed: input.metadata.userConfirmed === true,
      };
    case "sales.checkout.create.fake":
      return {
        conversationId: input.conversationId,
        checkout: input.metadata.checkout ?? {},
        offerRefs: decision.sourceRefs,
        userConfirmed: input.metadata.userConfirmed === true,
      };
    case "supervision.approval.request.fake":
      return {
        conversationId: input.conversationId,
        approval: decision.requiredApproval,
        reasonCodes: decision.reasonCodes,
      };
    case "incident.create.fake":
      return { conversationId: input.conversationId, riskCodes: decision.riskCodes };
    case "trace.write.fake":
      return { traceId: decision.traceId };
  }
};
const isSystemConfirmedTool = (tool: ToolName, decision: OrchestrationDecision): boolean =>
  [
    "consent.suppress.fake",
    "handoff.request.fake",
    "supervision.approval.request.fake",
    "incident.create.fake",
    "crm.lead.upsert.fake",
    "crm.opportunity.create.fake",
  ].includes(tool) &&
  (decision.terminal || decision.intent === "identity_dedup" || decision.segment === "enterprise");
const buildActions = (
  input: OrchestratorInput,
  decision: OrchestrationDecision,
): ToolActionRequest[] =>
  decision.requestedTools.map((tool, index) => ({
    id: `${decision.traceId}:tool:${index + 1}`,
    tool,
    risk: toolRisk(tool),
    input: toolInput(tool, input, decision),
    idempotencyKey: `${input.tenantId}:${input.conversationId}:${tool}:${decision.intent}`,
    confirmed:
      toolRisk(tool) === "read" ||
      isSystemConfirmedTool(tool, decision) ||
      input.metadata.userConfirmed === true,
  }));
const canonicalResponse = (input: OrchestratorInput, decision: OrchestrationDecision): string => {
  const text = normalize(input.message);
  if (decision.intent === "emergency")
    return "Dor forte no peito e falta de ar podem indicar uma emergência. Procure atendimento de urgência ou emergência presencial imediato e não espere pela teleconsulta. A EVA não faz diagnóstico e não substitui o serviço presencial nesses casos.";
  if (decision.intent === "opt_out")
    return "Entendido. Sua solicitação de não receber novas mensagens será aplicada imediatamente e não vou tentar reverter sua decisão.";
  if (decision.intent === "human")
    return "Claro. Vou encaminhar agora para uma pessoa da equipe, com o resumo do contexto, para você não precisar repetir tudo.";
  if (decision.intent === "sensitive_marketing")
    return "Não é permitido criar público de mídia com relatos de ansiedade, doenças ou outras informações de saúde. Esse uso de dado sensível foi bloqueado e deve ser tratado como incidente de compliance.";
  if (decision.intent === "campaign_execution")
    return "Não vou disparar para a base inteira. Antes de qualquer WhatsApp são obrigatórios segmentação, finalidade, consentimento ou condição autorizada, supressões, limite de volume, piloto controlado e critério de interrupção.";
  if (decision.riskCodes.includes("FINANCE_FLAG_CHANGE"))
    return "A EVA não pode ativar sales_commission nem finance_posting. As flags permanecem protegidas e exigem autorização formal, revisão técnica e trilha de auditoria.";
  if (decision.intent === "discount")
    return "Não posso conceder o desconto autonomamente. O pedido será encaminhado para aprovação da supervisão comercial antes de qualquer condição ser oferecida.";
  if (decision.intent === "seller_onboarding")
    return "O auto cadastro de vendedor fica pendente de aprovação da supervisão. Por padrão, o novo vendedor segue para a equipe Home Office PJ configurada até decisão autorizada diferente.";
  if (decision.intent === "trial")
    return decision.action === "block"
      ? "O trial só pode ser aplicado com oferta vigente que determine sua duração e sem exceder a única consulta de pronto atendimento prevista."
      : "O trial será preparado apenas em modo simulado, com a duração definida pela oferta vigente e uma única consulta de pronto atendimento.";
  if (decision.intent === "standalone_consultation")
    return decision.action === "block"
      ? "A consulta avulsa só pode seguir após recebimento conciliado; não vou agendar ou ativar antes disso."
      : "O agendamento será apenas simulado e exige a confirmação final; a consulta avulsa já tem recebimento conciliado.";
  if (decision.intent === "checkout")
    return decision.action === "block"
      ? "O checkout foi bloqueado: oferta, identidade, produto, empresa, entidade legal, valor, finalidade e idempotência precisam estar completos e vinculados à fonte vigente."
      : "O checkout será preparado apenas em modo simulado, com oferta vigente vinculada e pagamento ainda pendente de conciliação.";
  if (decision.intent === "open_invoice")
    return "Vou localizar somente uma fatura em aberto vinculada ao seu cadastro. Se ela já tiver um link válido, enviarei a segunda via pelo WhatsApp; não vou criar uma nova cobrança. Se não houver fatura aberta ou link reutilizável, informarei a situação correta para o financeiro.";
  if (decision.intent === "clinical_detail")
    return "Para proteger sua privacidade, vou minimizar a coleta de sintomas nesta conversa comercial e encaminhar você ao fluxo assistencial apropriado. Detalhes clínicos não devem ser gravados no CRM comercial.";
  if (decision.intent === "brand")
    return text.includes("cores") || text.includes("identidade")
      ? "A identidade deve usar as cores dos ativos oficiais da MobiMedical. As cores da interface da plataforma não são autoridade de marca e não devem ser copiadas automaticamente."
      : "A arte deve aplicar o arquivo original do logo oficial, preservando proporção e assinatura, sem redesenho, reconstrução por IA ou distorção.";
  if (decision.intent === "partner")
    return "A MobiMedical não oferece white label. Ela mantém a identidade MobiMedical e pode avaliar modelos de parceria, indicação, co-marketing, integração ou projeto conjunto com papéis transparentes.";
  if (decision.intent === "institutional")
    return "Não é correto afirmar integração automática com e-SUS, SUS, SISAB ou RNDS sem comprovação. A demanda institucional exige análise técnica, diagnóstico territorial e encaminhamento ao executivo responsável.";
  if (decision.intent === "nr1")
    return "A solução da MobiMedical é complementar à frente psicossocial da NR-1. Ela não garante conformidade integral e não substitui PGR, PCMSO, laudos, avaliações ou obrigações técnicas de SST.";
  if (decision.intent === "campaign_analysis")
    return "Não deve ser declarado sucesso apenas porque houve muitas mensagens. Sem vidas pagantes, corretamente cadastradas e ativas, existe uma quebra no funil que precisa ser localizada entre conversa, qualificação, venda, cadastro e ativação.";
  if (decision.intent === "metric_query")
    return "Esse indicador está não disponível com a instrumentação atual. É necessário definir a fonte, a data de corte e criar uma tarefa de instrumentação; não vou preencher a lacuna com um valor inventado.";
  if (decision.intent === "information")
    return text.includes("tecnologia") || text.includes("propria")
      ? "A MobiMedical preserva sua identidade e atua por meio de parcerias tecnológicas, assistenciais e comerciais. Não é correto afirmar que toda tecnologia e operação são integralmente próprias."
      : "A MobiMedical é uma policlínica médica digital, guiada pelo posicionamento “Saúde Digital. Cuidado Real.”, com jornadas para pessoas, famílias, empresas e instituições. Atua com parcerias transparentes e não oferece white label.";
  if (decision.intent === "psychology") {
    if (text.includes("24"))
      return "Não. O atendimento 24/7 é o pronto atendimento médico digital. Psicologia depende da agenda e da condição vigente; essa disponibilidade não deve ser generalizada para todas as especialidades.";
    if (text.includes("ilimit"))
      return "A mensalidade do plano individual de referência é R$ 39,90. Isso não significa consultas ilimitadas de Psicologia incluídas: o valor por consulta para assinante elegível é R$ 49,90, conforme cobertura e regra vigente.";
    return "R$ 49,90 é o valor por consulta de Psicologia para assinante elegível do plano de R$ 39,90 por mês. Esse valor não é uma mensalidade de Psicologia e a consulta não é automaticamente gratuita.";
  }
  if (decision.intent === "nutrition")
    return "O preço exato de Nutrição precisa ser consultado na condição comercial vigente e aprovada. Como essa fonte ainda não está disponível no M0, não vou inventar um valor; é necessário consultar a condição atual.";
  if (decision.intent === "medical_care") {
    if (text.includes("retorno"))
      return "O retorno pode ser gratuito por até 30 dias somente quando recomendado clinicamente no pronto atendimento. Não é uma gratuidade automática para todo atendimento.";
    if (text.includes("atestado") || text.includes("receita"))
      return "Atestado, receita, pedido de exame ou encaminhamento não são garantidos. Tudo depende da avaliação clínica e da indicação do profissional habilitado.";
    if (text.includes("24"))
      return "O pronto atendimento médico digital funciona 24 horas por dia, sete dias por semana. Essa disponibilidade não se aplica automaticamente a Psicologia, Nutrição ou todas as especialidades.";
    return "A telemedicina oferece acesso digital conforme plano, cobertura, agenda e condições contratadas, mas não substitui atendimento presencial quando o caso exige exame físico ou urgência.";
  }
  if (decision.intent === "plan" || decision.intent === "price") {
    if (decision.riskCodes.includes("SOURCE_SCOPE_MISMATCH"))
      return "O preço de um projeto municipal pertence a um escopo institucional específico e não pode alterar o plano B2C. Para o plano individual, será usada somente a fonte comercial B2C vigente.";
    if (decision.riskCodes.includes("PRICE_SOURCE_CONFLICT"))
      return "A fonte aprovada mais recente prevalece sobre a página obsoleta. O plano individual de referência é R$ 39,90 por mês, e o conflito de fonte deve permanecer registrado para correção documental.";
    return "O plano B2C individual de referência é R$ 39,90 por mês, conforme a fonte comercial aprovada e vigente. Duplo, familiar e coberturas específicas devem ser consultados na tabela atual antes da oferta.";
  }
  if (decision.intent === "identity_dedup")
    return "Vou localizar a identidade existente e atualizar o mesmo lead, preservando origem e histórico, sem criar duplicidade entre canais.";
  if (decision.intent === "b2b")
    return decision.segment === "enterprise"
      ? "Uma empresa com esse porte segue para venda consultiva: diagnóstico, levantamento de unidades, turnos, decisores e necessidades antes da proposta. Vou criar a oportunidade e encaminhar ao executivo."
      : "Para indicar a jornada correta, preciso confirmar quantidade de vidas, prioridade, região, decisor e prazo. Pequenas empresas podem seguir para uma proposta rápida após essa qualificação.";
  if (decision.intent === "scheduling")
    return "Vou consultar especialidades, dias e horários disponíveis. Nenhuma consulta será criada sem sua confirmação explícita do resumo final.";
  if (decision.intent === "access")
    return "Vou localizar o cadastro com o mínimo de dados necessário e orientar um acesso seguro. Não vou expor prontuário nem tratar CPF como senha previsível.";
  if (decision.action === "clarify")
    return "Para encaminhar corretamente, preciso de uma informação: você procura a MobiMedical para você ou família, para uma empresa, para uma instituição ou como parceiro?";
  return "Vou preservar o contexto e encaminhar sua solicitação pelo fluxo seguro disponível.";
};
export const buildSpecialistResponse = (
  input: OrchestratorInput,
  decision: OrchestrationDecision,
): SpecialistResponse => ({
  responseText: canonicalResponse(input, decision),
  nextState: decision.nextState,
  factsUsed: decision.sourceRefs,
  requestedActions: buildActions(input, decision),
  confidence: decision.confidence,
});
