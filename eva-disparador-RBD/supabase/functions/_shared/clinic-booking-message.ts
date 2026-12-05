/** Provider access URLs and prices are not payment instructions or approved offers. */
export function clinicBookingMessage(): string {
  return "[SYSTEM: agendamento registrado na clínica. Informe que o acesso ao atendimento deve ocorrer pela plataforma MobiMedical. Pagamento e valor comercial devem ser consultados no financeiro da EVA; não informe que o pagamento foi confirmado nem prometa valor promocional sem confirmação financeira.]";
}
