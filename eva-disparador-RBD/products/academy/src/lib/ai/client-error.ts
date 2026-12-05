const technicalAiErrorPattern = /(?:^\s*\{\s*"error"|\bopenai\b|openai_api_key|\bapi[_\s-]?key\b|\bai[_\s-]?api(?:call)?error\b|\bmodel\b|\bprovider\b|\bstream\b|\bquota\b|\brate limit\b|\binsufficient[_\s-]?quota\b|\bfieldErrors\b|\bformErrors\b|\binvalid input\b)/i;

export function isTechnicalAiFailure(message: string) {
  return technicalAiErrorPattern.test(message);
}

export function getAiErrorMessage(status?: number, message?: string) {
  if (status === 401 || status === 403) {
    return "A conexao com a IA precisa ser reautorizada. Avise o administrador da Academy.";
  }

  if (status === 429) {
    return "A IA atingiu o limite temporario de uso. Aguarde alguns minutos e tente novamente.";
  }

  if (message && !isTechnicalAiFailure(message)) {
    return message;
  }

  return "As simulacoes com IA estao indisponiveis no momento. Tente novamente em alguns minutos ou avise o administrador da Academy.";
}
