// WhatsApp is not an authenticated patient session.  This marker deliberately
// performs only a handoff to EVA's authenticated patient journey; it never
// accepts a CPF, creates a provider record, or grants access from a chat.
export const EVA_PATIENT_REGISTRATION_MARKER = "OPEN_EVA_PATIENT_REGISTRATION";
export type WhatsAppPatientRegistrationHandoff = {
  requested: boolean;
  responseWithoutMarker: string;
};

export function parseWhatsAppPatientRegistrationHandoff(
  response: string,
): WhatsAppPatientRegistrationHandoff {
  const lines = response.split(/\r?\n/);
  let requested = false;
  const remaining = lines.filter((line) => {
    if (line.trim() !== EVA_PATIENT_REGISTRATION_MARKER) return true;
    requested = true;
    return false;
  });
  return {
    requested,
    responseWithoutMarker: remaining
      .join("\n")
      .replace(/\n{3,}/g, "\n\n")
      .trim(),
  };
}

export function whatsappPatientRegistrationHandoffCopy(): string {
  return "Seu pedido de cadastro foi recebido, mas ainda não foi criada uma conta nem senha. O primeiro acesso ainda não está disponível por este link. Para proteger seus dados, não envie CPF ou senha pelo WhatsApp.";
}

function toBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

/**
 * The identifier by itself is not a credential. The URL additionally carries
 * an HMAC produced only by trusted Edge runtimes. We intentionally never put
 * that token into a database row, event payload, or application log.
 */
export async function signPatientFirstAccessChallenge(
  challengeId: string,
  signingSecret: string,
): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(signingSecret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(challengeId));
  return `${challengeId}.${toBase64Url(new Uint8Array(signature))}`;
}
