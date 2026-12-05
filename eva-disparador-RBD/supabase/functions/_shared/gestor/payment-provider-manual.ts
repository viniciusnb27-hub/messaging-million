// Adapter MANUAL do gateway de cobrança do GestorFlow: cobrança registrada no
// Flow sem gateway externo, com baixa manual. É o padrão do SQL para a
// organização sem configuração de gateway. Não tem credencial, não emite nada
// fora do Flow (emissão no-op) e não recebe webhook.

import { type PaymentProviderAdapter, PaymentRoutingError } from "./payment-gateway-core.ts";

export const manualPaymentProvider: PaymentProviderAdapter = {
  code: "MANUAL",
  displayName: "cobrança manual",
  external: false,
  loadCredentials: () => Promise.resolve(null),
  dueDateFor: (_receivableDueDate, today) => today,
  prepareIssue: () => Promise.resolve(),
  issueCharge: () => Promise.resolve({ issued: false, reused: false }),
  cancelCharge: () =>
    Promise.reject(
      new PaymentRoutingError("Cobrança manual não tem gateway externo para cancelar."),
    ),
  isRetryableFailure: () => false,
};
