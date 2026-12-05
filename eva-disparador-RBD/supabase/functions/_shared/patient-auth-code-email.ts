/**
 * E-mail com o código de acesso ao Portal do paciente, pelo adaptador de
 * e-mail (providers/email.ts, Resend). Usado pela Edge eva-patient-auth-send-code
 * (contas antigas sem celular) e pelo hook do WhatsApp (cópia do mesmo código).
 *
 * O endereço vem sempre do banco (e-mail confirmado da conta), nunca do
 * navegador. O texto não leva CPF, telefone nem link.
 */
import { createResendEmailProvider, type EmailProvider } from "./providers/email.ts";

export type PatientAuthCodeEmailKind = "login" | "copy";

export function patientAuthCodeEmail(code: string, kind: PatientAuthCodeEmailKind) {
  const subject = "Seu código de acesso ao Portal MobiMedical";
  const lead =
    kind === "copy"
      ? "Enviamos este código para o seu WhatsApp e também para este e-mail cadastrado."
      : "Use este código para entrar no Portal MobiMedical. Depois de entrar, o portal vai pedir o seu celular para enviar os próximos códigos pelo WhatsApp.";
  const text = [
    `Seu código de acesso ao Portal MobiMedical é ${code}.`,
    lead,
    "Ele vale por 10 minutos. Use-o somente na tela de acesso do portal e não compartilhe com ninguém.",
    "Se não foi você que pediu, ignore este e-mail: sem o código, ninguém entra na sua conta.",
  ].join("\n\n");
  const html = text
    .split("\n\n")
    .map(
      (line) => `<p>${line.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")}</p>`,
    )
    .join("");
  return { subject, text, html };
}

/** Lê RESEND_API_KEY e EVA_PATIENT_AUTH_EMAIL_FROM; sem eles, não há envio. */
export function patientAuthEmailProvider(
  env: (name: string) => string | undefined,
): { provider: EmailProvider; from: string } | null {
  const apiKey = env("RESEND_API_KEY")?.trim() ?? "";
  const from = env("EVA_PATIENT_AUTH_EMAIL_FROM")?.trim() ?? "";
  if (!apiKey || !from) return null;
  return { provider: createResendEmailProvider({ apiKey }), from };
}

export async function sendPatientAuthCodeEmail(input: {
  provider: EmailProvider;
  from: string;
  to: string;
  code: string;
  kind: PatientAuthCodeEmailKind;
  idempotencyKey: string;
}): Promise<boolean> {
  if (!/^\d{6}$/.test(input.code) || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(input.to)) return false;
  const message = patientAuthCodeEmail(input.code, input.kind);
  const result = await input.provider.send({
    from: input.from,
    to: input.to,
    subject: message.subject,
    text: message.text,
    html: message.html,
    idempotencyKey: input.idempotencyKey,
    tags: [{ name: "category", value: "patient_auth_code" }],
  });
  return Boolean(result.providerMessageId);
}
