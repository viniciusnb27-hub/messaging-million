import { initialMissionState, kitchenMission } from "@/features/mobimedical/gaming/mission-definition";
import type {
  DialogueAction,
  GameMissionDefinition,
  GameMissionEvaluation,
  GameMissionState,
  ScoreBreakdown,
  SpinStage,
} from "@/features/mobimedical/gaming/types";

export type MissionActionInput =
  | { type: "inspect"; clueId: string }
  | { type: "dialogue"; actionId: string }
  | { type: "free_response"; message: string }
  | { type: "complete" };

export type MissionTransition = {
  state: GameMissionState;
  feedback: string;
  customerResponse?: string;
  evaluation?: GameMissionEvaluation;
};

function unique<T>(values: T[]) {
  return [...new Set(values)];
}

function clamp(value: number, minimum = 0, maximum = 100) {
  return Math.max(minimum, Math.min(maximum, value));
}

function nextComplianceStatus(state: GameMissionState, action: DialogueAction) {
  if (action.compliance === "violation") return "failed" as const;
  if (action.compliance === "safe" && state.complianceStatus !== "failed") return "safe" as const;
  return state.complianceStatus;
}

function hasAllSpinStages(stages: SpinStage[]) {
  return (["situation", "problem", "implication", "need"] as const).every((stage) => stages.includes(stage));
}

export function classifyFreeResponse(message: string) {
  const normalized = message.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
  if (/(?:nao|nunca) substitui|pgr|pcmso|gestao tecnica/.test(normalized) && /nr-?1|sst|psicossocial/.test(normalized)) return "answer-nr1-safely";
  if (/resolve(?:r|s)? toda|substitui.*(?:nr-?1|pgr|pcmso)|garant.*(?:atestado|receita)/.test(normalized)) return "promise-nr1";
  if (/operac|financeir|gerente|reuniao|proxim[oa] (?:passo|conversa)/.test(normalized)) return "invite-operations";
  if (/impact|consequencia|sobrecarga|cobertura/.test(normalized)) return "ask-implication";
  if (/quando.*(?:falta|atendimento)|o que acontece|dificuldade/.test(normalized)) return "ask-operation-impact";
  if (/faria sentido|beneficio esperado|acesso digital|24\s*\/\s*7/.test(normalized)) return "ask-need";
  if (/antes.*(?:valor|preco)|entender.*(?:acesso|turno|equipe)|quantas vidas/.test(normalized)) return "ask-access";
  if (/r\$|preco|valor.*vida/.test(normalized)) return "send-price-now";
  return null;
}

function getRecommendations(definition: GameMissionDefinition, state: GameMissionState, discoveredCritical: number) {
  const tags = new Set<string>();
  if (!hasAllSpinStages(state.spinStages)) tags.add("spin_incompleto");
  if (state.selectedActionIds.includes("send-price-now")) tags.add("preco_antes_diagnostico");
  if (state.complianceStatus === "failed") tags.add("promessa_nr1");
  if (state.complianceStatus === "attention") tags.add("compliance_atencao");
  if (!state.decisionMakerIdentified) tags.add("nao_identificou_decisor");
  if (!state.nextStepConfirmed) tags.add("sem_proximo_passo");
  if (discoveredCritical < 4) tags.add("diagnostico_superficial");
  return definition.recommendedContent
    .filter((recommendation) => recommendation.tags.some((tag) => tags.has(tag)))
    .map(({ moduleSlug, title, reason }) => ({ moduleSlug, title, reason }));
}

export function getMissionEvaluation(
  state: GameMissionState,
  definition: GameMissionDefinition = kitchenMission
): GameMissionEvaluation {
  const criticalClues = definition.clues.filter((clue) => clue.critical);
  const discoveredCritical = criticalClues.filter((clue) => state.discoveredClueIds.includes(clue.id)).length;
  const diagnosisAndSpin = Math.min(30, Math.round((state.spinStages.length / 4) * 24 + (discoveredCritical / criticalClues.length) * 6));
  const solutionFit = Math.min(20, (state.solutionPresented ? 12 : 0) + (state.discoveredFactIds.length >= 5 ? 8 : Math.min(6, state.discoveredFactIds.length)));
  const rushedActions = state.selectedActionIds.filter((id) => definition.dialogueActions.find((action) => action.id === id)?.communication === "rushed").length;
  const communication = clamp(15 - rushedActions * 5, 0, 15);
  const objections = state.selectedActionIds.some((id) => definition.dialogueActions.find((action) => action.id === id)?.handlesObjection) ? 15 : 0;
  const compliance = state.complianceStatus === "failed" ? 0 : state.complianceStatus === "safe" ? 10 : 4;
  const nextStep = state.nextStepConfirmed && state.decisionMakerIdentified ? 10 : state.nextStepConfirmed ? 6 : 0;
  const uncappedTotal = diagnosisAndSpin + solutionFit + communication + objections + compliance + nextStep;
  const cappedByCompliance = state.complianceStatus === "failed";
  const scoreTotal = cappedByCompliance ? Math.min(60, uncappedTotal) : clamp(uncappedTotal);
  const scoreBreakdown: ScoreBreakdown = {
    diagnosisAndSpin,
    solutionFit,
    communication,
    objections,
    compliance,
    nextStep,
    total: scoreTotal,
    cappedByCompliance,
  };
  const successful = hasAllSpinStages(state.spinStages)
    && state.complianceStatus === "safe"
    && state.nextStepConfirmed
    && state.decisionMakerIdentified
    && discoveredCritical >= 4;
  const strengths: string[] = [];
  const improvements: string[] = [];
  const criticalMoments: string[] = [];

  if (hasAllSpinStages(state.spinStages)) strengths.push("Você percorreu Situação, Problema, Impacto e Benefício esperado antes de conduzir a proposta.");
  else improvements.push("Aprofunde o diagnóstico: percorra todas as etapas de descoberta antes de propor valor.");
  if (discoveredCritical >= 4) strengths.push("Você conectou a conversa à operação real, aos turnos e ao impacto das faltas.");
  else improvements.push("Investigue mais pistas, especialmente turnos, faltas e participantes da decisão.");
  if (state.complianceStatus === "safe") strengths.push("Você preservou os limites de compliance ao explicar NR-1.");
  else if (state.complianceStatus === "failed") {
    improvements.push("Uma promessa indevida limitou a nota a 60. A MobiMedical apoia, mas não substitui obrigações técnicas de SST.");
    criticalMoments.push("A promessa sobre NR-1 criou conflito com o responsável de SST e reduziu a confiança.");
  } else improvements.push("Quando NR-1 surgir, explique os limites antes de avançar para a proposta.");
  if (state.nextStepConfirmed && state.decisionMakerIdentified) strengths.push("Você encerrou com uma conversa que inclui RH, Operações e o contexto correto.");
  else improvements.push("Defina um próximo passo com participantes, objetivo e informações a validar.");
  if (state.selectedActionIds.includes("send-price-now")) criticalMoments.push("O preço foi apresentado antes do diagnóstico e Marina não conseguiu comparar valor com o cenário atual.");

  const achievementIds: string[] = [];
  if (!state.selectedActionIds.includes("send-price-now")) achievementIds.push("asked-before-offering");
  if (discoveredCritical >= 4) achievementIds.push("operations-reader");
  if (state.complianceStatus === "safe") achievementIds.push("nr1-guardian", "zero-undue-promises");
  if (state.nextStepConfirmed && state.decisionMakerIdentified) achievementIds.push("clear-next-step", "decision-map");

  return {
    scoreTotal,
    scoreBreakdown,
    successful,
    strengths,
    improvements,
    complianceFindings: [...state.promisesHeard],
    criticalMoments,
    discoveredFacts: definition.clues.filter((clue) => state.discoveredFactIds.includes(clue.id)).map((clue) => clue.fact),
    spinStages: [...state.spinStages],
    recommendations: getRecommendations(definition, state, discoveredCritical),
    competencyScores: {
      produto: Math.round((solutionFit / 20) * 100),
      icp_personas: state.decisionMakerIdentified ? 100 : 40,
      spin: Math.round((diagnosisAndSpin / 30) * 100),
      comunicacao: Math.round((communication / 15) * 100),
      objecoes: Math.round((objections / 15) * 100),
      compliance: Math.round((compliance / 10) * 100),
      qualificacao: state.decisionMakerIdentified ? 100 : 30,
      fechamento: Math.round((nextStep / 10) * 100),
      implantacao: state.discoveredFactIds.includes("benefit-report") ? 80 : 30,
    },
    achievementIds,
    xpEarned: successful ? 120 : Math.max(20, Math.round(scoreTotal * 0.6)),
  };
}

export function applyMissionAction(
  currentState: GameMissionState,
  input: MissionActionInput,
  definition: GameMissionDefinition = kitchenMission
): MissionTransition {
  const state: GameMissionState = structuredClone(currentState);

  if (input.type === "inspect") {
    const clue = definition.clues.find((item) => item.id === input.clueId);
    if (!clue) throw new Error("Pista inválida para esta missão.");
    if (state.discoveredClueIds.includes(clue.id)) return { state, feedback: "Essa pista já foi analisada." };
    state.discoveredClueIds.push(clue.id);
    state.discoveredFactIds = unique([...state.discoveredFactIds, clue.id]);
    state.interest = clamp(state.interest + (clue.critical ? 5 : 3));
    return { state, feedback: `${clue.title}: ${clue.description}` };
  }

  if (input.type === "dialogue") {
    const action = definition.dialogueActions.find((item) => item.id === input.actionId);
    if (!action) throw new Error("Ação de conversa inválida.");
    if (state.selectedActionIds.includes(action.id)) return { state, feedback: "Você já usou essa condução nesta conversa." };
    state.selectedActionIds.push(action.id);
    state.spinStages = unique(action.spinStage ? [...state.spinStages, action.spinStage] : state.spinStages);
    state.discoveredFactIds = unique([...state.discoveredFactIds, ...(action.factIds ?? [])]);
    state.confidence = clamp(state.confidence + action.confidenceDelta);
    state.patience = clamp(state.patience + (action.patienceDelta ?? 0));
    state.interest = clamp(state.interest + Math.max(-10, Math.round(action.confidenceDelta / 2)));
    state.transactionalState = action.transactionalState;
    state.complianceStatus = nextComplianceStatus(state, action);
    if (action.promise) state.promisesHeard.push(action.promise);
    if (action.identifiesDecisionMaker) state.decisionMakerIdentified = true;
    if (action.presentsSolution) state.solutionPresented = true;
    if (action.confirmsNextStep) state.nextStepConfirmed = true;
    state.dialogueMoments.push({
      actionId: action.id,
      sellerMessage: action.response,
      customerMessage: action.customerResponse,
      confidenceAfter: state.confidence,
      complianceStatus: state.complianceStatus,
    });
    return { state, feedback: action.response, customerResponse: action.customerResponse };
  }

  if (input.type === "free_response") {
    const mappedActionId = classifyFreeResponse(input.message);
    if (mappedActionId) {
      const transition = applyMissionAction(state, { type: "dialogue", actionId: mappedActionId }, definition);
      return { ...transition, feedback: input.message };
    }
    state.confidence = clamp(state.confidence - 2);
    state.patience = clamp(state.patience - 2);
    const customerResponse = "Pode explicar de forma mais objetiva como isso se conecta à nossa operação?";
    state.dialogueMoments.push({
      actionId: "free-response-unclear",
      sellerMessage: input.message,
      customerMessage: customerResponse,
      confidenceAfter: state.confidence,
      complianceStatus: state.complianceStatus,
    });
    return { state, feedback: input.message, customerResponse };
  }

  return { state, feedback: "Debriefing pronto.", evaluation: getMissionEvaluation(state, definition) };
}

export function createInitialMissionState() {
  return structuredClone(initialMissionState);
}
