// Regras de segurança da segunda via (L21), puras para teste sem rede.
//
// * O código de acesso (OTP) só volta na resposta em ambiente local, de teste
//   ou de desenvolvimento E com a flag PUBLIC_PAYMENT_DEMO_OTP=true. Sem
//   APP_ENV, ou com qualquer outro valor (staging, pilot, production), nunca.
// * A resposta da busca por CPF/CNPJ é a mesma exista ou não o cliente.
// * Limite de buscas por IP e por documento, lido da configuração do portal.

const DEMO_OTP_ENVIRONMENTS: ReadonlySet<string> = new Set(["local", "test", "development"]);

export function demoOtpAllowed(appEnv: string | undefined, flag: string | undefined): boolean {
  return (
    DEMO_OTP_ENVIRONMENTS.has((appEnv ?? "").trim().toLowerCase()) &&
    (flag ?? "").trim().toLowerCase() === "true"
  );
}

export interface LookupLimits {
  perIp: number;
  perIdentifier: number;
  windowMinutes: number;
}

function bounded(value: unknown, fallback: number, min: number, max: number): number {
  const number = Number(value ?? fallback);
  if (!Number.isFinite(number)) return fallback;
  return Math.min(Math.max(Math.trunc(number), min), max);
}

/** publicPaymentPortal.lookupLimits do tenant, com padrões seguros. */
export function lookupLimits(raw: unknown): LookupLimits {
  const limits =
    raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  return {
    perIp: bounded(limits.perIp, 10, 1, 100),
    perIdentifier: bounded(limits.perIdentifier, 5, 1, 50),
    windowMinutes: bounded(limits.windowMinutes, 15, 1, 1440),
  };
}

export const LOOKUP_MESSAGE = "Se os dados estiverem cadastrados, enviaremos um código de acesso.";
export const RATE_LIMIT_MESSAGE = "Muitas tentativas. Aguarde alguns minutos.";
export const CHALLENGE_MINUTES = 10;

/**
 * Corpo da resposta da busca. Mesmas chaves e mesma forma com ou sem
 * cliente: o challengeId da busca sem cliente é uma isca que a conferência do
 * código trata como um desafio real. O contato mascarado não é devolvido,
 * porque revelaria que o documento é cliente.
 */
export function lookupAcceptedBody(input: {
  challengeId: string;
  expiresAt: string;
  demoOtp?: string;
}): Record<string, unknown> {
  return {
    accepted: true,
    challengeId: input.challengeId,
    expiresAt: input.expiresAt,
    message: LOOKUP_MESSAGE,
    ...(input.demoOtp ? { demoOtp: input.demoOtp } : {}),
  };
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isUuid(value: string): boolean {
  return UUID.test(value);
}

/** Resultado da conferência da isca (SQL) para o mesmo texto do desafio real. */
export function decoyVerificationMessage(result: unknown): string {
  if (result === "EXPIRED") return "Código expirado.";
  if (result === "BLOCKED") return "Acesso bloqueado por excesso de tentativas.";
  return "Código inválido.";
}
