import { z } from "zod";

export const crmRecordSchema = z.object({
  leadType: z.string().min(1, "Tipo de lead é obrigatório"),
  livesCount: z.coerce.number().min(1, "Número de vidas é obrigatório"),
  mainPain: z.string().min(3, "Dor principal é obrigatória"),
  indicatedProduct: z.string().min(3, "Produto indicado é obrigatório"),
  mainObjection: z.string().min(3, "Objeção principal é obrigatória"),
  presentedPrice: z.string().min(3, "Preço apresentado é obrigatório"),
  nextStep: z.string().min(3, "Próximo passo é obrigatório"),
  followUpDate: z.string().min(8, "Data de follow-up é obrigatória"),
  conversationSummary: z.string().min(10, "Resumo da conversa é obrigatório"),
});

export const leadAssignSchema = z.object({
  leadId: z.string().min(1),
  sellerId: z.string().min(1),
});

export const leadClassifySchema = z.object({
  livesCount: z.coerce.number().min(0),
  interest: z.string().default(""),
  pain: z.string().optional(),
  askedPrice: z.boolean().optional(),
  askedMeeting: z.boolean().optional(),
  decisionMaker: z.boolean().optional(),
  urgency: z.string().optional(),
});

export type CrmRecordInput = z.infer<typeof crmRecordSchema>;
