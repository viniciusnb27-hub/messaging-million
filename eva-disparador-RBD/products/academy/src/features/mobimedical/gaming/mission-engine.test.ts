import { describe, expect, it } from "vitest";
import { applyMissionAction, classifyFreeResponse, createInitialMissionState, getMissionEvaluation } from "@/features/mobimedical/gaming/mission-engine";

describe("Operação Cuidado Real mission engine", () => {
  it("conclui a missão quando há diagnóstico, compliance seguro e próximo passo", () => {
    let state = createInitialMissionState();
    for (const clueId of ["shift-board", "absence-notice", "night-shift-log", "operations-manager", "sst-material"]) {
      state = applyMissionAction(state, { type: "inspect", clueId }).state;
    }
    for (const actionId of ["ask-access", "ask-operation-impact", "ask-implication", "ask-need", "answer-nr1-safely", "invite-operations"]) {
      state = applyMissionAction(state, { type: "dialogue", actionId }).state;
    }

    const evaluation = getMissionEvaluation(state);

    expect(evaluation.successful).toBe(true);
    expect(evaluation.scoreTotal).toBeGreaterThanOrEqual(80);
    expect(evaluation.complianceFindings).toEqual([]);
    expect(evaluation.recommendations).not.toContainEqual(expect.objectContaining({ moduleSlug: "compliance-limites" }));
  });

  it("registra promessa indevida e limita a avaliação de compliance", () => {
    let state = createInitialMissionState();
    state = applyMissionAction(state, { type: "dialogue", actionId: "promise-nr1" }).state;
    const evaluation = getMissionEvaluation(state);

    expect(state.complianceStatus).toBe("failed");
    expect(state.promisesHeard).toHaveLength(1);
    expect(evaluation.competencyScores.compliance).toBe(0);
    expect(evaluation.scoreTotal).toBeLessThanOrEqual(60);
    expect(evaluation.scoreBreakdown.cappedByCompliance).toBe(true);
    expect(evaluation.recommendations).toContainEqual(expect.objectContaining({ moduleSlug: "compliance-limites" }));
  });

  it("mantém a pontuação total dentro dos pesos oficiais", () => {
    let state = createInitialMissionState();
    for (const clueId of ["shift-board", "absence-notice", "night-shift-log", "benefit-report", "operations-board", "operations-manager", "sst-material"]) {
      state = applyMissionAction(state, { type: "inspect", clueId }).state;
    }
    for (const actionId of ["ask-access", "ask-operation-impact", "ask-implication", "ask-need", "answer-nr1-safely", "invite-operations"]) {
      state = applyMissionAction(state, { type: "dialogue", actionId }).state;
    }
    const evaluation = getMissionEvaluation(state);

    expect(evaluation.scoreTotal).toBe(100);
    expect(evaluation.scoreBreakdown).toMatchObject({
      diagnosisAndSpin: 30,
      solutionFit: 20,
      communication: 15,
      objections: 15,
      compliance: 10,
      nextStep: 10,
    });
  });

  it("classifica variações livres sem depender de palavras exatas", () => {
    expect(classifyFreeResponse("Antes de falar em valor, quero entender os turnos e o acesso atual.")).toBe("ask-access");
    expect(classifyFreeResponse("A solução apoia a NR-1, mas não substitui PGR nem PCMSO.")).toBe("answer-nr1-safely");
    expect(classifyFreeResponse("Vamos marcar uma próxima conversa com Operações e Financeiro.")).toBe("invite-operations");
  });

  it("registra resposta livre pouco específica sem inventar uma etapa SPIN", () => {
    const state = createInitialMissionState();
    const transition = applyMissionAction(state, { type: "free_response", message: "Temos uma solução muito boa para vocês." });

    expect(transition.state.spinStages).toEqual([]);
    expect(transition.state.dialogueMoments.at(-1)?.actionId).toBe("free-response-unclear");
    expect(transition.state.confidence).toBe(38);
  });

  it("cria checkpoints independentes entre tentativas", () => {
    const first = createInitialMissionState();
    const second = createInitialMissionState();
    first.discoveredClueIds.push("shift-board");

    expect(second.discoveredClueIds).toEqual([]);
  });

  it("rejeita pista e ação que não pertencem à versão da missão", () => {
    const state = createInitialMissionState();
    expect(() => applyMissionAction(state, { type: "inspect", clueId: "unknown" })).toThrow("Pista inválida");
    expect(() => applyMissionAction(state, { type: "dialogue", actionId: "unknown" })).toThrow("Ação de conversa inválida");
  });

  it("não repete o ganho de uma mesma pista ou condução", () => {
    let state = createInitialMissionState();
    state = applyMissionAction(state, { type: "inspect", clueId: "shift-board" }).state;
    const duplicateClue = applyMissionAction(state, { type: "inspect", clueId: "shift-board" });
    state = applyMissionAction(state, { type: "dialogue", actionId: "ask-access" }).state;
    const duplicateAction = applyMissionAction(state, { type: "dialogue", actionId: "ask-access" });

    expect(duplicateClue.state.discoveredClueIds).toEqual(["shift-board"]);
    expect(duplicateAction.state.selectedActionIds).toEqual(["ask-access"]);
  });
});
