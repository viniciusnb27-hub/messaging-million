/**
 * What the patient sees while waiting for the WhatsApp code (sign-up, login,
 * "Esqueci meu PIN"). The server never says whether a code was sent (that
 * would reveal whether the CPF or phone has an account), so the screen says
 * when it was requested, how long delivery can take and how long it is valid.
 */

/** A code is valid for 10 minutes (Auth and the database agree on this). */
export const PATIENT_OTP_VALID_MS = 10 * 60_000;
/** The WhatsApp delivery usually takes seconds; after a minute, show what to do. */
export const PATIENT_OTP_DELIVERY_MS = 60_000;
/** The database stops accepting a code after 5 wrong attempts. */
export const PATIENT_OTP_MAX_ATTEMPTS = 5;

/** "14:05" in the patient's own clock. */
export function patientOtpClock(at: number): string {
  return new Date(at).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
}

export function patientOtpSentMessage(at: number): string {
  return `Pedimos o código às ${patientOtpClock(at)}. Ele pode levar até 1 minuto para chegar no WhatsApp e vale por 10 minutos.`;
}

export const PATIENT_OTP_EXPIRED_MESSAGE =
  "Este código venceu: ele vale por 10 minutos. Toque em “Reenviar código” e use o da mensagem mais recente.";
export const PATIENT_OTP_TOO_MANY_MESSAGE =
  "Foram várias tentativas com código errado e este código deixou de valer. Toque em “Reenviar código” para receber outro.";
export const PATIENT_OTP_WRONG_MESSAGE =
  "Código incorreto. Confira os 6 números da mensagem mais recente do WhatsApp e tente de novo.";

/**
 * The server answers a wrong, expired or used-up code alike. The screen knows
 * when the code was requested and how many tries were made, which tells the
 * patient the right next step without asking the server anything else.
 */
export function patientOtpRefusalMessage(sentAt: number | null, failedAttempts: number): string {
  if (sentAt !== null && Date.now() - sentAt > PATIENT_OTP_VALID_MS)
    return PATIENT_OTP_EXPIRED_MESSAGE;
  if (failedAttempts >= PATIENT_OTP_MAX_ATTEMPTS) return PATIENT_OTP_TOO_MANY_MESSAGE;
  return PATIENT_OTP_WRONG_MESSAGE;
}
