// WhatsApp conversations are not authenticated beneficiary sessions. Never let
// agent configuration or generated markers impersonate the canonical actor.
export const LEGACY_CLINIC_PROVIDER_EFFECTS = false;

export function redirectLegacyClinicAction(response: string): string {
  if (
    !/\b(?:CREATE_CLINIC_ACCOUNT|CREATE_TEST_ACCOUNT|SEND_REGISTRATION_LINK|CREATE_CONSULTATION|CREATE_APPOINTMENT|GET_MAGIC_LINK|MAGIC_LINK|CREATE_PATIENT|GET_SPECIALTIES|GET_DAYS|GET_TIMES)\b/i.test(
      response,
    )
  )
    return response;
  return "Para cuidar da sua saúde, entre na EVA com sua conta e acesse Minha Saúde. Selecione o beneficiário para verificar o teste grátis ou benefício e iniciar o atendimento com segurança.";
}
