import { classifyLead, calculateLeadScore, suggestProduct } from "@/lib/rules/scoring";

export const leadService = {
  classify(input: {
    livesCount: number;
    interest: string;
    pain?: string;
    askedPrice?: boolean;
    askedMeeting?: boolean;
    decisionMaker?: boolean;
    urgency?: string;
  }) {
    const leadScore = calculateLeadScore(input);
    return {
      type: classifyLead(input.livesCount, input.interest),
      leadScore,
      suggestedProduct: suggestProduct(input.livesCount, input.interest),
    };
  },
};
