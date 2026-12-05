import { getPracticeChallenge } from "@/features/mobimedical/gaming/practice-content";
import type { GamePracticeResult } from "@/features/mobimedical/gaming/types";

export function evaluatePracticeAnswer(challengeId: string, choiceId: string): GamePracticeResult {
  const challenge = getPracticeChallenge(challengeId);
  if (!challenge) throw new Error("Desafio de prática não encontrado.");
  const choice = challenge.choices.find((item) => item.id === choiceId);
  if (!choice) throw new Error("Resposta inválida para este desafio.");
  return {
    challengeId,
    correct: choice.correct,
    score: choice.correct ? 100 : 0,
    xpEarned: choice.correct ? 20 : 5,
    feedback: choice.feedback,
    explanation: challenge.explanation,
    competency: challenge.competency,
  };
}

export function getCareerTitle(totalXp: number) {
  if (totalXp >= 1_200) return "Guardião da Confiança";
  if (totalXp >= 700) return "Estrategista Mobi";
  if (totalXp >= 350) return "Consultor de Cuidado";
  if (totalXp >= 120) return "Investigador de Necessidades";
  return "Observador da Operação";
}
