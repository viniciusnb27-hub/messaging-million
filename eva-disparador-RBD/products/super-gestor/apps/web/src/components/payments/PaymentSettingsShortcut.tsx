import { Link } from "react-router-dom";
import { ArrowRight } from "lucide-react";
import { Card, EmptyState, Skeleton } from "../ui";
import { PaymentStatusList } from "./PaymentStatusList";
import { usePaymentSettings } from "./use-payment-settings";
import "./payments.css";

/** Atalho em Configurações para o card "Recebimentos" de Integrações. */
export function PaymentSettingsShortcut() {
  const query = usePaymentSettings();
  return (
    <Card
      title="Recebimentos"
      description="Gateway de cobrança, chave do Asaas e webhook."
      action={
        <Link
          className="yatta-button yatta-button-secondary yatta-button-sm"
          to="/integracoes#recebimentos"
        >
          Configurar <ArrowRight size={14} />
        </Link>
      }
    >
      {query.isLoading ? (
        <Skeleton />
      ) : query.error ? (
        <EmptyState title="Falha ao carregar os recebimentos" description={query.error.message} />
      ) : query.data ? (
        <PaymentStatusList settings={query.data} compact />
      ) : null}
    </Card>
  );
}
