import type { ClinicEmergencyCancelResult } from "@/lib/eva/clinic-emergency-cancel";

export type EmergencyCancelMessage = {
  /** status: a calm confirmation; alert: the visit was not ended. */
  tone: "status" | "alert";
  text: string;
  support?: boolean;
};

export const EMERGENCY_CANCEL_CONFIRM_TEXT =
  "Você vai sair da fila. Se o médico ainda não entrou, a consulta é encerrada.";

/**
 * What the patient reads after "Encerrar consulta", in plain Portuguese. A new
 * visit is promised only when the server confirmed it (newVisitAvailable).
 */
export function emergencyCancelMessage(
  result: ClinicEmergencyCancelResult | "RETRY",
): EmergencyCancelMessage {
  if (result === "RETRY")
    return {
      tone: "alert",
      text: "Não foi possível encerrar a consulta agora. Confira sua conexão e tente de novo.",
    };
  switch (result.outcome) {
    case "CANCELED":
      return {
        tone: "status",
        text: result.newVisitAvailable
          ? "Consulta encerrada. Você saiu da fila e pode iniciar um novo atendimento quando quiser."
          : "Consulta encerrada. Você saiu da fila.",
      };
    case "ALREADY_ENDED":
      return { tone: "status", text: "Esta consulta já estava encerrada." };
    case "NOT_OPEN":
      return { tone: "status", text: "Não encontramos uma consulta em aberto." };
    case "IN_CARE":
      return {
        tone: "alert",
        text: "Um médico já está atendendo você, então a consulta não foi encerrada. Volte para ela em “Continuar pronto atendimento”.",
      };
    case "UNAVAILABLE":
      return {
        tone: "alert",
        text: "Não é possível encerrar esta consulta por aqui. Você pode voltar para ela em “Continuar pronto atendimento”.",
      };
    default:
      return {
        tone: "alert",
        text: "Não conseguimos encerrar a consulta agora. Tente de novo em alguns instantes. Se continuar, chame a equipe MobiMedical no WhatsApp.",
        support: true,
      };
  }
}
