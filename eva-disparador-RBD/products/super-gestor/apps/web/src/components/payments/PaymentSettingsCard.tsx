import { useEffect, useRef, useState, type FormEvent } from "react";
import { toast } from "sonner";
import { Button, Card, EmptyState, Skeleton } from "../ui";
import {
  asaasEnvironmentLabels,
  asaasEnvironments,
  paymentGatewayLabels,
  paymentGateways,
  type AsaasEnvironment,
  type PaymentGateway,
  type PaymentSettings,
} from "../../lib/payment-settings";
import { AsaasAutoSetup } from "./AsaasAutoSetup";
import { AsaasSetup } from "./AsaasSetup";
import { PaymentStatusList } from "./PaymentStatusList";
import { usePaymentSettings, useSetPaymentGateway } from "./use-payment-settings";
import "./payments.css";

export const PAYMENT_SETTINGS_ANCHOR = "recebimentos";

const gatewayDescriptions: Record<PaymentGateway, string> = {
  ASAAS: "Pix e boleto emitidos no Asaas, com baixa automática pelo webhook.",
  MANUAL: "Cobrança registrada no sistema, sem gateway externo; a baixa é feita pela equipe.",
};

const environmentDescriptions: Record<AsaasEnvironment, string> = {
  SANDBOX: "Cobranças de teste, sem dinheiro real.",
  PRODUCTION: "Cobranças reais para os clientes.",
};

function GatewayForm({ settings }: { settings: PaymentSettings }) {
  const [gateway, setGateway] = useState<PaymentGateway>(settings.gateway);
  const [environment, setEnvironment] = useState<AsaasEnvironment>(settings.asaasEnvironment);
  const [error, setError] = useState<string>();
  const mutation = useSetPaymentGateway();

  useEffect(() => {
    setGateway(settings.gateway);
    setEnvironment(settings.asaasEnvironment);
  }, [settings.gateway, settings.asaasEnvironment]);

  const changed = gateway !== settings.gateway || environment !== settings.asaasEnvironment;
  const goingToProduction =
    gateway === "ASAAS" &&
    environment === "PRODUCTION" &&
    settings.asaasEnvironment !== "PRODUCTION";
  const asaasWithoutKey = gateway === "ASAAS" && !settings.asaasKeyConfigured;

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(undefined);
    mutation.mutate(
      { organizationId: settings.organizationId, gateway, asaasEnvironment: environment },
      {
        onSuccess: () => toast.success("Gateway de recebimento salvo."),
        onError: (cause) => setError(cause.message),
      },
    );
  }

  return (
    <form className="payments-stack" onSubmit={handleSubmit}>
      <fieldset className="payments-fieldset">
        <legend>Gateway de recebimento</legend>
        <div className="payments-options">
          {paymentGateways.map((option) => (
            <label className="payments-option" key={option}>
              <input
                type="radio"
                name="payment-gateway"
                value={option}
                checked={gateway === option}
                onChange={() => setGateway(option)}
              />
              <span>
                <strong>{paymentGatewayLabels[option]}</strong>
                <span>{gatewayDescriptions[option]}</span>
              </span>
            </label>
          ))}
        </div>
      </fieldset>

      {gateway === "ASAAS" && (
        <fieldset className="payments-fieldset">
          <legend>Ambiente do Asaas</legend>
          <div className="payments-options">
            {asaasEnvironments.map((option) => (
              <label className="payments-option" key={option}>
                <input
                  type="radio"
                  name="asaas-environment"
                  value={option}
                  checked={environment === option}
                  onChange={() => setEnvironment(option)}
                />
                <span>
                  <strong>{asaasEnvironmentLabels[option]}</strong>
                  <span>{environmentDescriptions[option]}</span>
                </span>
              </label>
            ))}
          </div>
        </fieldset>
      )}

      {goingToProduction && (
        <p className="payments-note payments-note-warning" role="status">
          Em Produção as cobranças são reais. Use a chave de API da conta de produção do Asaas.
        </p>
      )}
      {asaasWithoutKey && (
        <p className="payments-note payments-note-info">
          {settings.gateway === "ASAAS"
            ? "Cadastre a chave de API abaixo para o Asaas emitir as cobranças."
            : "Salve o gateway para ver o passo a passo do Asaas."}
        </p>
      )}
      {error && (
        <p className="payments-note payments-note-danger" role="alert">
          {error}
        </p>
      )}

      <div className="card-actions">
        <Button type="submit" disabled={!changed || mutation.isPending}>
          {mutation.isPending ? "Salvando..." : "Salvar gateway"}
        </Button>
      </div>
    </form>
  );
}

export function PaymentSettingsCard({ webhookUrl }: { webhookUrl?: string } = {}) {
  const query = usePaymentSettings();
  const cardRef = useRef<HTMLElement>(null);

  useEffect(() => {
    if (window.location.hash === `#${PAYMENT_SETTINGS_ANCHOR}` && query.data) {
      cardRef.current?.scrollIntoView?.({ behavior: "smooth", block: "start" });
    }
  }, [query.data]);

  return (
    <section id={PAYMENT_SETTINGS_ANCHOR} ref={cardRef} className="payments-card">
      <Card
        title="Recebimentos"
        description="Escolha onde este parceiro recebe as cobranças dos clientes."
      >
        {query.isLoading ? (
          <Skeleton className="detail-skeleton" />
        ) : query.error ? (
          <EmptyState title="Falha ao carregar os recebimentos" description={query.error.message} />
        ) : query.data ? (
          <div className="payments-stack">
            <PaymentStatusList settings={query.data} />
            <GatewayForm settings={query.data} />
            {(query.data.gateway === "ASAAS" || query.data.asaasKeyConfigured) && (
              <>
                <AsaasSetup settings={query.data} webhookUrl={webhookUrl} />
                <AsaasAutoSetup settings={query.data} />
              </>
            )}
          </div>
        ) : null}
      </Card>
    </section>
  );
}
