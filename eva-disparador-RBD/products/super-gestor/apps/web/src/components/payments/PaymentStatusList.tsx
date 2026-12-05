import { Badge } from "../ui";
import {
  asaasEnvironmentLabels,
  paymentGatewayLabels,
  type PaymentSettings,
} from "../../lib/payment-settings";

export function PaymentStatusList({
  settings,
  compact = false,
}: {
  settings: PaymentSettings;
  compact?: boolean;
}) {
  const usesAsaas = settings.gateway === "ASAAS";
  return (
    <dl
      className={compact ? "payments-status payments-status-compact" : "payments-status"}
      aria-label="Status dos recebimentos"
    >
      <div>
        <dt>Gateway ativo</dt>
        <dd>
          <Badge tone="info">
            {paymentGatewayLabels[settings.gateway]}
            {usesAsaas ? ` · ${asaasEnvironmentLabels[settings.asaasEnvironment]}` : ""}
          </Badge>
        </dd>
      </div>
      <div>
        <dt>Chave de API do Asaas</dt>
        <dd>
          {settings.asaasKeyConfigured ? (
            <Badge tone="success">Chave configurada</Badge>
          ) : (
            <Badge tone={usesAsaas ? "warning" : "neutral"}>
              {usesAsaas ? "Chave pendente" : "Não usada"}
            </Badge>
          )}
        </dd>
      </div>
      <div>
        <dt>Webhook do Asaas</dt>
        <dd>
          {settings.asaasWebhookConfigured ? (
            <Badge tone="success">Webhook configurado</Badge>
          ) : (
            <Badge tone={usesAsaas ? "warning" : "neutral"}>
              {usesAsaas ? "Webhook pendente" : "Não usado"}
            </Badge>
          )}
        </dd>
      </div>
    </dl>
  );
}
