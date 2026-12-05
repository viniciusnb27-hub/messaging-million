import {
  complianceRisks,
  leadLevels,
  productPrices,
  quizQuestions,
} from "@/lib/data/content";
import type {
  ComplianceFinding,
  ComplianceStatus,
  CrmRecord,
  LeadAccess,
  LeadLevel,
  LeadLevelId,
  LeadType,
  QuizResult,
  QuizQuestion,
  Seller,
} from "@/lib/types";

const scoreThresholds: Array<{ max: number; level: LeadLevelId }> = [
  { max: 70, level: 0 },
  { max: 78, level: 1 },
  { max: 85, level: 2 },
  { max: 90, level: 3 },
  { max: 94, level: 4 },
  { max: Number.POSITIVE_INFINITY, level: 5 },
];
const minScoreForApproval = 90;
const minLevelForApproval = 3;
const minSimulationsForApproval = 2;
const minCrmCompletionForApproval = 100;

function hasActiveBlock(blockedUntil?: string) {
  if (!blockedUntil) return false;
  const blocked = Date.parse(blockedUntil);
  return Number.isFinite(blocked) && blocked > Date.now();
}

export function getLevelByScore(score: number): LeadLevel {
  const threshold = scoreThresholds.find((item) => score < item.max);
  return leadLevels.find((level) => level.id === threshold?.level) ?? leadLevels[0];
}

export function isSellerApproved(seller: Seller): boolean {
  if (seller.complianceStatus !== "safe") return false;
  if (hasActiveBlock(seller.blockedUntil)) return false;
  if (seller.scoreTotal < minScoreForApproval) return false;
  if (seller.currentLevel < minLevelForApproval) return false;
  if (seller.simulationsPassed < minSimulationsForApproval) return false;
  if (seller.crmCompletionRate < minCrmCompletionForApproval) return false;
  return true;
}

export function getLeadAccess(seller: Seller): LeadAccess {
  if (hasActiveBlock(seller.blockedUntil)) {
    return {
      status: "blocked",
      level: leadLevels[0],
      typeDeLead: "Sem leads",
      dailyLimit: 0,
      blockedReason: "Seu acesso a leads está em pausa temporária. Conclua o ajuste indicado pela Academy antes de voltar a receber novos leads.",
      missingRequirements: ["Aguardar o fim da pausa de leads ou solicitar revisão administrativa"],
      nextLevel: leadLevels[1],
    };
  }

  const current = seller.complianceStatus === "failed" || seller.scoreTotal < 70
    ? leadLevels[0]
    : getLevelByScore(seller.scoreTotal);
  const nextLevel = leadLevels.find((level) => level.id === current.id + 1);
  const missingRequirements = getMissingRequirements(seller, current, nextLevel);

  if (seller.complianceStatus === "failed") {
    return {
      status: "blocked",
      level: leadLevels[0],
      typeDeLead: "Sem leads",
      dailyLimit: 0,
      blockedReason:
        "Você ainda não pode receber leads porque existe risco comercial/regulatório. Refaça o módulo de Compliance para liberar sua jornada.",
      missingRequirements,
      nextLevel,
    };
  }

  if (seller.scoreTotal < 70) {
    return {
      status: "blocked",
      level: leadLevels[0],
      typeDeLead: "Sem leads",
      dailyLimit: 0,
      blockedReason: "Score abaixo de 70. Continue aprendizado e simulações para liberar leads frios.",
      missingRequirements,
      nextLevel,
    };
  }

  return {
    status: current.id >= 3 ? "released" : "limited",
    level: current,
    typeDeLead: current.leadType,
    dailyLimit: current.dailyLimit,
    missingRequirements,
    nextLevel,
  };
}

export function resolveComplianceStatusAfterQuiz(result: Pick<QuizResult, "complianceFailed">): ComplianceStatus {
  return result.complianceFailed ? "failed" : "safe";
}

function getMissingRequirements(
  seller: Seller,
  current: LeadLevel,
  nextLevel?: LeadLevel
) {
  const target = nextLevel ?? current;
  const missing: string[] = [];

  if (seller.scoreTotal < target.minScore) {
    missing.push(`Atingir score ${target.minScore}`);
  }
  if (target.id >= 2 && seller.simulationsPassed < 2) {
    missing.push("Passar em 2 simulações");
  }
  if (target.id >= 3 && !seller.spinSimulationPassed) {
    missing.push("Aprovar simulação SPIN");
  }
  if (target.id >= 3 && !seller.objectionSimulationPassed) {
    missing.push("Aprovar simulação de objeções");
  }
  if (target.id >= 3 && seller.crmCompletionRate < 100) {
    missing.push("Completar CRM obrigatório");
  }
  if (target.id >= 4 && seller.complianceViolations > 0) {
    missing.push("Manter histórico sem infrações");
  }

  return missing.length ? missing : ["Manter performance e CRM completo"];
}

export function detectComplianceRisks(text: string): ComplianceFinding[] {
  const normalized = text.toLocaleLowerCase("pt-BR");
  return complianceRisks
    .filter((risk) => normalized.includes(risk.phrase.toLocaleLowerCase("pt-BR")))
    .map((risk) => ({ ...risk, matchedText: risk.phrase }));
}

export function calculateLeadScore(input: {
  livesCount?: number;
  pain?: string;
  askedPrice?: boolean;
  askedMeeting?: boolean;
  decisionMaker?: boolean;
  interest?: string;
  urgency?: string;
}) {
  let score = 0;
  if (input.livesCount && input.livesCount > 0) score += 20;
  if (input.pain && input.pain.trim().length > 8) score += 20;
  if (input.askedPrice) score += 10;
  if (input.askedMeeting) score += 25;
  if (input.decisionMaker) score += 25;
  if ((input.livesCount ?? 0) > 50) score += 20;
  if (input.interest?.toLocaleLowerCase("pt-BR").includes("nr-1")) score += 15;
  if (input.urgency === "Alta") score += 15;
  return score;
}

export function classifyLead(livesCount: number, interest: string): LeadType {
  const normalized = interest.toLocaleLowerCase("pt-BR");
  if (normalized.includes("nr-1")) return "NR-1";
  if (normalized.includes("especial")) return "Especialidades";
  if (normalized.includes("psico") || normalized.includes("nutri")) return "Saúde mental";
  if (normalized.includes("combo")) return "Combo";
  if (livesCount <= 1) return "B2C individual";
  if (livesCount <= 4) return "B2C família";
  if (livesCount <= 10) return "B2B pequeno";
  if (livesCount <= 50) return "B2B médio";
  if (livesCount <= 300) return "B2B grande";
  return "Enterprise";
}

export function suggestProduct(livesCount: number, interest: string) {
  const normalized = interest.toLocaleLowerCase("pt-BR");
  if (normalized.includes("nr-1")) return productPrices.find((item) => item.id === "nr1-isolado")!;
  if (livesCount <= 1) return productPrices.find((item) => item.id === "b2c-individual")!;
  if (livesCount === 2) return productPrices.find((item) => item.id === "b2c-duplo")!;
  if (livesCount <= 4) return productPrices.find((item) => item.id === "b2c-familiar")!;
  if (livesCount > 300) return productPrices.find((item) => item.id === "escala-300")!;
  if (livesCount > 100) return productPrices.find((item) => item.id === "escala-100")!;
  if (livesCount > 50) return productPrices.find((item) => item.id === "escala-50")!;
  if (livesCount > 25) return productPrices.find((item) => item.id === "escala-25")!;
  if (livesCount > 6) return productPrices.find((item) => item.id === "escala-6")!;
  return productPrices.find((item) => item.id === "combo-b2b")!;
}

export function validateCrm(record: CrmRecord) {
  const required: Array<keyof CrmRecord> = [
    "leadType",
    "livesCount",
    "mainPain",
    "indicatedProduct",
    "mainObjection",
    "presentedPrice",
    "nextStep",
    "followUpDate",
    "conversationSummary",
  ];
  const missing = required.filter((field) => {
    const value = record[field];
    return value === "" || value === 0 || value == null;
  });
  return { completed: missing.length === 0, missing };
}

export function evaluateQuiz(answers: Record<string, string>, questions: QuizQuestion[] = quizQuestions): QuizResult {
  const byBlock: QuizResult["byBlock"] = {};
  let earned = 0;
  let total = 0;
  const errors: string[] = [];
  let complianceFailed = false;

  for (const question of questions) {
    const correct = answers[question.id] === question.correctAnswer;
    total += question.weight;
    byBlock[question.block] ??= { correct: 0, total: 0, score: 0 };
    byBlock[question.block].total += 1;

    if (correct) {
      earned += question.weight;
      byBlock[question.block].correct += 1;
      byBlock[question.block].score += question.weight;
    } else {
      errors.push(question.question);
      if (question.block === "Compliance") complianceFailed = true;
    }
  }

  const percentage = Math.round((earned / total) * 100);
  return {
    totalScore: earned,
    percentage,
    passed: percentage >= 80 && !complianceFailed,
    complianceFailed,
    byBlock,
    errors,
  };
}

const quizBlockLearningModules: Record<string, { slug: string; title: string }> = {
  Produto: { slug: "produto-mobimedical", title: "Produto MobiMedical" },
  "Preços": { slug: "produto-mobimedical", title: "Produto MobiMedical" },
  "PreÃ§os": { slug: "produto-mobimedical", title: "Produto MobiMedical" },
  Precos: { slug: "produto-mobimedical", title: "Produto MobiMedical" },
  Compliance: { slug: "compliance-limites", title: "Compliance e limites da venda" },
  "SPIN Selling": { slug: "spin-selling", title: "SPIN Selling aplicado à MobiMedical" },
  "ObjeÃ§Ãµes": { slug: "objecoes", title: "Objeções" },
  "Objeções": { slug: "objecoes", title: "Objeções" },
  Objecoes: { slug: "objecoes", title: "Objeções" },
  "Escrita comercial": { slug: "fechamento-proximo-passo", title: "Fechamento e próximo passo" },
  "Venda consultiva": { slug: "venda-consultiva", title: "Venda consultiva" },
  "Oratória e comunicação": { slug: "oratoria-comunicacao", title: "Oratória e comunicação" },
  "Análise Transacional": { slug: "analise-transacional", title: "Análise Transacional aplicada a vendas" },
  "Fechamento": { slug: "fechamento-proximo-passo", title: "Fechamento e próximo passo" },
};

export function getLearningModuleForQuizBlock(block: QuizQuestion["block"]) {
  return quizBlockLearningModules[block] ?? quizBlockLearningModules[block.normalize("NFD").replace(/[\u0300-\u036f]/g, "")];
}

export function getNextBestAction(seller: Seller) {
  if (seller.complianceStatus !== "safe") return "Revise Compliance antes de receber novos leads.";
  if (!seller.spinSimulationPassed) return "Faça simulação SPIN para desbloquear B2B qualificado.";
  if (!seller.objectionSimulationPassed) return "Treine objeção: 'Está caro'.";
  if (seller.crmCompletionRate < 100) return "Complete os campos obrigatórios do CRM.";
  if (seller.scoreTotal < 90) return "Realize simulação NR-1 avançada para chegar ao Nível 4.";
  return "Você está pronto para leads quentes. Mantenha SLA e CRM completo.";
}

export function applyPenalty(score: number, penalty: "wrong_price" | "clinical_promise" | "no_next_step" | "crm_incomplete") {
  if (penalty === "wrong_price") return Math.max(0, score - 15);
  if (penalty === "no_next_step") return Math.max(0, score - 5);
  if (penalty === "crm_incomplete") return Math.max(0, score - 3);
  if (penalty === "clinical_promise") return 0;
  return score;
}
