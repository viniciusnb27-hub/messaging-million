// Public receptive channel selected by the product owner on 2026-09-22.
// This is a customer-initiated link, not authorization for outbound delivery.
export const MOBIMEDICAL_RECEPTIVE_PHONE = "5541997264473";
export const MOBIMEDICAL_RECEPTIVE_LABEL = "(41) 99726-4473";
export const MOBIMEDICAL_REGISTRATION_URL =
  `https://wa.me/${MOBIMEDICAL_RECEPTIVE_PHONE}?text=` +
  encodeURIComponent("Olá! Quero me cadastrar na MobiMedical e criar meu acesso.");
export const MOBIMEDICAL_PLAN_SUPPORT_URL =
  `https://wa.me/${MOBIMEDICAL_RECEPTIVE_PHONE}?text=` +
  encodeURIComponent("Olá! Preciso de ajuda com o meu plano no portal do paciente MobiMedical.");

// Floating WhatsApp button of the patient host (login, sign-up and portal), chosen by the
// owner on 2026-10-30: (41) 9726-4160, as given (old 8-digit Paraná number; wa.me resolves it).
export const MOBIMEDICAL_WHATSAPP_FLOAT_PHONE = "554197264160";
/** Fixed greeting per area of the patient host: never a CPF, name or other personal data. */
export function patientWhatsAppFloatUrl(pathname: string) {
  const text = pathname.startsWith("/cliente/")
    ? "Olá! Sou paciente MobiMedical e preciso de ajuda no portal."
    : "Olá! Preciso de ajuda para entrar ou me cadastrar no Portal MobiMedical.";
  return `https://wa.me/${MOBIMEDICAL_WHATSAPP_FLOAT_PHONE}?text=${encodeURIComponent(text)}`;
}

// While the Asaas checkout permit is off (EVA_ASAAS_CHECKOUT_ENABLED), a plan
// or proposal is saved with no PIX link. The patient must not read that as an
// error or wait for a refresh that will not help.
export const PATIENT_PIX_PENDING_MESSAGE =
  "Seu pedido foi registrado. O pagamento por PIX no portal ainda está sendo liberado. Para concluir o pagamento agora, chame a equipe MobiMedical no WhatsApp.";
