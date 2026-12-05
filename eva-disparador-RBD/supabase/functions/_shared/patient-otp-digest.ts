// Hash do código de 6 dígitos (primeiro acesso e recuperação de senha do
// paciente). Revisão de segurança 25/10, item 25.
//
// SHA-256 puro de 6 dígitos se desfaz em um milhão de tentativas: quem lesse a
// tabela teria o código. Aqui o hash é HMAC-SHA256 com um pepper que fica fora
// do banco e é amarrado ao desafio, então o mesmo código em outro desafio dá
// outro hash. O pepper é EVA_PATIENT_OTP_PEPPER (mínimo 32 caracteres) e, sem
// ele, uma chave derivada da service role, que toda Edge já recebe. O formato
// continua 64 hexadecimais, o que as colunas e RPCs já aceitam.
//
// Quem emite (eva-patient-first-access-otp-worker) e quem confere
// (eva-patient-first-access-request e eva-patient-password-recovery) usam esta
// mesma função. Um código emitido antes da troca deixa de valer; ele vence em
// 10 minutos e o paciente pede outro.

import { hmacSha256Hex as hmacHex } from "./hash.ts";

function otpPepper(): string | null {
  const deno = (globalThis as { Deno?: { env?: { get(name: string): string | undefined } } }).Deno;
  const pepper = deno?.env?.get("EVA_PATIENT_OTP_PEPPER")?.trim() ?? "";
  if (pepper.length >= 32) return `pepper:${pepper}`;
  const serviceKey = deno?.env?.get("SUPABASE_SERVICE_ROLE_KEY")?.trim() ?? "";
  return serviceKey.length >= 32 ? `service:${serviceKey}` : null;
}

/** HMAC do código para o desafio; null quando o servidor não tem o pepper. */
export async function patientOtpDigest(challengeId: string, otp: string): Promise<string | null> {
  const pepper = otpPepper();
  if (!pepper) return null;
  // Uma chave só para OTP de paciente, separada de qualquer outro uso do segredo.
  const key = await hmacHex(pepper, "eva-patient-otp:v1");
  return hmacHex(key, `${challengeId.toLowerCase()}:${otp}`);
}
