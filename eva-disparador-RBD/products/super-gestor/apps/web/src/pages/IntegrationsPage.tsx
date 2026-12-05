import { Activity, RotateCcw } from "lucide-react";
import { Badge, Button, Card, EmptyState, Skeleton } from "../components/ui";
import { StatusBadge } from "../components/StatusBadge";
import { useIntegrations } from "../data/platform-data";
import { useTenantRuntime } from "../config/TenantRuntime";
import { PaymentSettingsCard, usePaymentSettings } from "../components/payments";
import { paymentGatewayLabels, type PaymentGateway } from "../lib/payment-settings";
import {
  generalStatusLabel,
  integrationModeLabel,
  integrationProviderLabel,
  normalizeStatusCode,
} from "../lib/status-labels";

type IntegrationKey = "eva" | "paglog" | "asaas" | "mobimedical" | "signature";

/** MANUAL é liberado pela chave `paglog` do tenant (integração alternativa ao Asaas). */
const providerKey: Record<string, IntegrationKey> = {
  EVA: "eva",
  MANUAL: "paglog",
  ASAAS: "asaas",
  MOBIMEDICAL: "mobimedical",
  ASSINATURA: "signature",
  SIGNATURE: "signature",
};

const gatewayProviders: Record<string, PaymentGateway> = {
  ASAAS: "ASAAS",
  MANUAL: "MANUAL",
};

export function IntegrationsPage() {
  const query = useIntegrations();
  const paymentSettings = usePaymentSettings();
  const { tenant, hasModule } = useTenantRuntime();
  if (query.isLoading) return <Skeleton className="detail-skeleton" />;
  if (query.error) {
    return <EmptyState title="Falha ao carregar integrações" description={query.error.message} />;
  }

  const activeGateway = paymentSettings.data?.gateway;
  const integrations = (query.data ?? []).filter((integration) => {
    const key = providerKey[normalizeStatusCode(integration.provider)];
    return key ? Boolean(tenant.integrations[key]?.enabled) : true;
  });
  const portal = tenant.publicPaymentPortal;

  return (
    <div className="page-stack">
      <PaymentSettingsCard />

      <div className="integration-grid">
        {integrations.map((integration) => {
          const gateway = gatewayProviders[normalizeStatusCode(integration.provider)];
          const status = generalStatusLabel(integration.status);
          const mode = integrationModeLabel(integration.mode);
          return (
            <Card key={integration.provider}>
              <div className="integration-card">
                <div className="integration-icon">
                  <Activity />
                </div>
                <div>
                  <h2>{integrationProviderLabel(integration.provider)}</h2>
                  <p>
                    {gateway && activeGateway
                      ? gateway === activeGateway
                        ? "Gateway em uso nos recebimentos"
                        : "Alternativa de gateway (não está em uso)"
                      : `Último evento: ${integration.lastEvent}`}
                  </p>
                </div>
                <StatusBadge
                  status={{
                    label: status.label,
                    tone: status.tone === "neutral" ? "warning" : status.tone,
                  }}
                />
              </div>
              <div className="integration-meta">
                <span>Modo</span>
                <strong>{mode.label}</strong>
              </div>
            </Card>
          );
        })}

        {hasModule("public_payment_portal") && (
          <Card>
            <div className="integration-card">
              <div className="integration-icon">
                <Activity />
              </div>
              <div>
                <h2>Portal de segunda via</h2>
                <p>
                  CPF/CNPJ, código de verificação e emissão
                  {activeGateway ? ` pelo ${paymentGatewayLabels[activeGateway]}` : ""}
                </p>
              </div>
              <Badge tone="success">Configurado</Badge>
            </div>
            <div className="integration-meta">
              <span>Segurança</span>
              <strong>
                {portal?.requireOtp === false
                  ? "Sem código de verificação"
                  : "Código de verificação obrigatório"}
              </strong>
            </div>
          </Card>
        )}
      </div>

      <Card title="Processamento em segundo plano">
        <div className="health-row">
          <div>
            <span>Entradas aguardando</span>
            <strong>0</strong>
          </div>
          <div>
            <span>Saídas aguardando</span>
            <strong>0</strong>
          </div>
          <div>
            <span>Novas tentativas</span>
            <strong>0</strong>
          </div>
          <div>
            <span>Falhas definitivas</span>
            <strong>0</strong>
          </div>
          <Button variant="secondary">
            <RotateCcw size={16} /> Reprocessar selecionados
          </Button>
        </div>
      </Card>
    </div>
  );
}
