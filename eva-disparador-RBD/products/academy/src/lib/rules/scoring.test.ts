import { describe, expect, it } from "vitest";
import {
  calculateLeadScore,
  classifyLead,
  detectComplianceRisks,
  evaluateQuiz,
  getLearningModuleForQuizBlock,
  getLeadAccess,
  isSellerApproved,
  resolveComplianceStatusAfterQuiz,
  suggestProduct,
  validateCrm,
} from "@/lib/rules/scoring";
import type { Seller } from "@/lib/types";

const readySeller: Seller = {
  id: "seller-test",
  name: "Seller Test",
  email: "seller@yatta.test",
  role: "seller",
  scoreTotal: 87,
  currentLevel: 3,
  complianceStatus: "safe",
  dailyLeadLimit: 10,
  leadsAssignedToday: 0,
  responseRate: 90,
  conversionRate: 20,
  simulationsPassed: 4,
  spinSimulationPassed: true,
  objectionSimulationPassed: true,
  crmCompletionRate: 100,
  complianceViolations: 0,
  recurringErrors: [],
};

describe("commercial rules", () => {
  it("releases level 3 access for a ready seller", () => {
    const access = getLeadAccess(readySeller);
    expect(access.status).toBe("released");
    expect(access.level.id).toBe(3);
    expect(access.dailyLimit).toBe(10);
  });

  it("blocks sellers with failed compliance", () => {
    const access = getLeadAccess({ ...readySeller, complianceStatus: "failed" });
    expect(access.status).toBe("blocked");
    expect(access.blockedReason).toContain("risco comercial");
  });

  it("respects a temporary lead pause even when the seller has a high score", () => {
    const access = getLeadAccess({
      ...readySeller,
      scoreTotal: 98,
      blockedUntil: new Date(Date.now() + 60_000).toISOString(),
    });

    expect(access.status).toBe("blocked");
    expect(access.dailyLimit).toBe(0);
  });

  it("restores compliance after a quiz with every compliance answer correct", () => {
    expect(resolveComplianceStatusAfterQuiz({ complianceFailed: false })).toBe("safe");
    expect(resolveComplianceStatusAfterQuiz({ complianceFailed: true })).toBe("failed");
  });

  it("detects prohibited compliance language", () => {
    const risks = detectComplianceRisks("Tem receita garantida e substitui PCMSO.");
    expect(risks).toHaveLength(2);
    expect(risks[0].severity).toBe("critical");
  });

  it("scores and classifies a hot NR-1 lead", () => {
    expect(
      calculateLeadScore({
        livesCount: 120,
        pain: "Adequação NR-1 urgente",
        askedPrice: true,
        askedMeeting: true,
        decisionMaker: true,
        interest: "NR-1",
        urgency: "Alta",
      })
    ).toBe(150);
    expect(classifyLead(120, "NR-1")).toBe("NR-1");
  });

  it("suggests scale pricing for large companies", () => {
    expect(suggestProduct(125, "combo").id).toBe("escala-100");
  });

  it("validates required CRM fields", () => {
    const result = validateCrm({
      leadType: "",
      livesCount: "",
      mainPain: "",
      indicatedProduct: "",
      mainObjection: "",
      presentedPrice: "",
      nextStep: "",
      followUpDate: "",
      conversationSummary: "",
    });
    expect(result.completed).toBe(false);
    expect(result.missing.length).toBe(9);
  });

  it("fails quiz when compliance is wrong", () => {
    const result = evaluateQuiz({ q5: "Sim, se o cliente insistir" });
    expect(result.complianceFailed).toBe(true);
    expect(result.passed).toBe(false);
  });

  it("maps quiz errors to focused learning modules", () => {
    expect(getLearningModuleForQuizBlock("Compliance")).toEqual({ slug: "compliance-limites", title: "Compliance e limites da venda" });
    expect(getLearningModuleForQuizBlock("SPIN Selling")).toEqual({ slug: "spin-selling", title: "SPIN Selling aplicado à MobiMedical" });
    expect(getLearningModuleForQuizBlock("Objeções")).toEqual({ slug: "objecoes", title: "Objeções" });
    expect(getLearningModuleForQuizBlock("Oratória e comunicação")).toEqual({ slug: "oratoria-comunicacao", title: "Oratória e comunicação" });
    expect(getLearningModuleForQuizBlock("Fechamento")).toEqual({ slug: "fechamento-proximo-passo", title: "Fechamento e próximo passo" });
  });

  it("approves seller only when operational requirements are met", () => {
    expect(
      isSellerApproved({
        ...readySeller,
        approved: false,
        scoreTotal: 90,
        currentLevel: 3,
        simulationsPassed: 2,
        crmCompletionRate: 100,
        complianceStatus: "safe",
      })
    ).toBe(true);

    expect(
      isSellerApproved({
        ...readySeller,
        approved: false,
        scoreTotal: 88,
        currentLevel: 3,
        simulationsPassed: 2,
        crmCompletionRate: 100,
        complianceStatus: "safe",
      })
    ).toBe(false);
  });
});
