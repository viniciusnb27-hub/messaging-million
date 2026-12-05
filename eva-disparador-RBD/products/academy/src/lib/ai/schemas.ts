import { z } from "zod";

export const criterionScoresSchema = z.object({
  produto: z.number().min(0).max(20),
  preco: z.number().min(0).max(15),
  compliance: z.number().min(0).max(20),
  spin: z.number().min(0).max(15),
  consultiva: z.number().min(0).max(10),
  objecoes: z.number().min(0).max(10),
  comunicacao: z.number().min(0).max(5),
  crm: z.number().min(0).max(5),
});

export const evaluationReportSchema = z.object({
  score_total: z.number().min(0).max(100),
  aprovado: z.boolean(),
  nivel: z.string(),
  scores: criterionScoresSchema,
  erros_graves: z.array(z.string()),
  pontos_fortes: z.array(z.string()),
  pontos_a_melhorar: z.array(z.string()),
  feedback_para_o_vendedor: z.string(),
  violacoes_compliance: z.array(z.string()),
  liberacao_de_leads: z.object({
    status: z.enum(["bloqueado", "limitado", "liberado"]),
    tipo_de_lead: z.string(),
    limite_diario: z.number(),
  }),
  proxima_acao: z.string(),
});

export const reviewConversationSchema = z.object({
  conversationText: z.string().min(10),
  leadId: z.string().optional(),
});

export const simulateClientSchema = z.object({
  simulationId: z.string(),
  messages: z.array(
    z.object({
      role: z.enum(["user", "assistant", "system"]),
      content: z.string(),
    })
  ),
});

export type EvaluationReportOutput = z.infer<typeof evaluationReportSchema>;
