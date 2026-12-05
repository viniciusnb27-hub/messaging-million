import { simulationScenarios } from "@/lib/data/content";
import { detectComplianceRisks } from "@/lib/rules/scoring";
import type { EvaluationReport } from "@/lib/types";

const safeFeedback =
  "Boa condução. Agora aprofunde o diagnóstico antes de apresentar preço e mantenha linguagem clínica segura.";

export function fallbackClientReply(simulationId: string, lastSellerMessage: string) {
  const scenario = simulationScenarios.find((item) => item.id === simulationId) ?? simulationScenarios[0];
  const risks = detectComplianceRisks(lastSellerMessage);
  const lower = lastSellerMessage.toLocaleLowerCase("pt-BR");
  const askedQuestion = lastSellerMessage.includes("?");

  if (risks.length) {
    return "Isso me preocupa. Você pode explicar sem prometer resultado clínico ou substituir obrigações técnicas?";
  }
  if (lower.includes("preço") || lower.includes("r$")) {
    return "Antes do preço, queria entender se você sabe aplicar isso à minha operação. Que perguntas você faria para não me passar algo desalinhado?";
  }
  if (askedQuestion) {
    return `Faz sentido. No meu caso, a principal dor é ${scenario.pain.toLocaleLowerCase("pt-BR")}. Como a MobiMedical resolveria isso na prática?`;
  }
  return scenario.objections[0] ?? scenario.openingMessage;
}

export function fallbackEvaluation(transcript: string): EvaluationReport {
  const risks = detectComplianceRisks(transcript);
  const questionCount = (transcript.match(/\?/g) ?? []).length;
  const hasPrice = /r\$|49,90|29,90|99,00|39,90/i.test(transcript);
  const hasNextStep = /agendar|proposta|simulação|próximo passo|posso te mandar/i.test(transcript);
  const score = Math.max(
    0,
    Math.min(
      100,
      62 + Math.min(questionCount, 5) * 5 + (hasPrice ? 8 : 0) + (hasNextStep ? 10 : 0) - risks.length * 25
    )
  );
  const critical = risks.filter((risk) => risk.severity === "critical");

  return {
    score_total: score,
    aprovado: score >= 80 && critical.length === 0,
    nivel: score >= 90 ? "B2B quente" : score >= 85 ? "B2B qualificado" : score >= 78 ? "B2C + B2B pequeno" : score >= 70 ? "Leads frios" : "Bloqueado",
    scores: {
      produto: Math.min(20, score * 0.2),
      preco: hasPrice ? 13 : 7,
      compliance: critical.length ? 0 : 20,
      spin: Math.min(15, questionCount * 3),
      consultiva: hasNextStep ? 8 : 5,
      objecoes: 8,
      comunicacao: 4,
      crm: 3,
    },
    erros_graves: critical.map((risk) => risk.reason),
    pontos_fortes: [
      questionCount >= 3 ? "Fez perguntas de diagnóstico" : "Manteve a conversa ativa",
      hasNextStep ? "Conduziu para próximo passo" : "Demonstrou intenção consultiva",
    ],
    pontos_a_melhorar: [
      questionCount < 3 ? "Faça pelo menos 3 perguntas antes de preço" : "Aprofunde implicação e impacto",
      ...risks.map((risk) => `Troque "${risk.phrase}" por linguagem segura`),
    ],
    feedback_para_o_vendedor: risks.length ? "Risco de compliance detectado. Corrija a linguagem antes de receber novos leads." : safeFeedback,
    violacoes_compliance: risks.map((risk) => risk.phrase),
    liberacao_de_leads: {
      status: score >= 85 && critical.length === 0 ? "liberado" : score >= 70 ? "limitado" : "bloqueado",
      tipo_de_lead: score >= 85 ? "B2B qualificado" : score >= 70 ? "B2C frio" : "Sem leads",
      limite_diario: score >= 85 ? 10 : score >= 70 ? 3 : 0,
    },
    proxima_acao: critical.length ? "Refazer módulo de Compliance" : "Realizar simulação avançada de objeções",
  };
}
