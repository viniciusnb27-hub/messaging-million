// Answers of the patient BFF that the access screens (CPF + PIN, WhatsApp code,
// PIN creation) explain in their own words. Shared by the login and the sign-up.
export const PATIENT_LOGIN_ERRORS: Record<string, string> = {
  // A PIN created before the account PIN (17/10) only works in the browser
  // where it was made; elsewhere it fails like a wrong PIN. The server cannot
  // say which case it is without revealing whether the CPF has an account.
  pin_invalid:
    "CPF ou PIN não conferem. Confira os números. Se esqueceu o PIN, receba um código no WhatsApp e crie um novo PIN: ele vale em qualquer aparelho.",
  pin_locked:
    "Por segurança, o acesso por PIN deste CPF foi pausado depois de várias tentativas erradas. Receba um código no WhatsApp e crie um novo PIN agora: isso libera seu acesso.",
  pin_rate_limited:
    "Muitas tentativas seguidas a partir desta rede. Receba um código no WhatsApp e crie um novo PIN, ou tente de novo mais tarde.",
  patient_auth_unavailable:
    "O sistema está instável agora. Aguarde alguns minutos e tente de novo. Seus dados não foram perdidos.",
};

// On the code step the server answers a wrong, expired or used-up code with
// authentication_required; patientOtpRefusalMessage tells them apart.
export const patientLoginSafeError = (error: unknown) =>
  (error instanceof Error && PATIENT_LOGIN_ERRORS[error.message]) ||
  "Não foi possível concluir. Confira os dados e tente novamente.";
