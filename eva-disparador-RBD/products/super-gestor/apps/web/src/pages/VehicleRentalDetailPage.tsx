import { ArrowLeft, CircleAlert, RefreshCw } from "lucide-react";
import { Link, useParams } from "react-router-dom";
import { GenerateContractButton } from "../components/contracts";
import { Button, Card, Skeleton } from "../components/ui";
import { RentalActionsCard } from "../components/rentals/RentalActionsCard";
import { RentalChargesCard } from "../components/rentals/RentalChargesCard";
import { RentalFinesCard } from "../components/rentals/RentalFinesCard";
import { RentalInspectionsCard } from "../components/rentals/RentalInspectionsCard";
import { RentalSummary } from "../components/rentals/RentalSummary";
import { RentalTimelineCard } from "../components/rentals/RentalTimelineCard";
import { brl, dateTimeBR } from "../components/rentals/rental-labels";
import { useRentalAction, useRentalOperation } from "../components/rentals/use-rental-operation";
import type { RentalOperationView } from "../components/rentals/rental-types";
import "../components/rentals/rentals.css";

function SettlementCard({ view }: { view: RentalOperationView }) {
  const settlement = view.settlement;
  if (!settlement) return null;
  return (
    <Card
      title="Acerto final"
      description={`Devolução em ${dateTimeBR(settlement.returnedAt)} · ${
        settlement.status === "SETTLED" ? "quitado" : "aguardando pagamento do saldo"
      }`}
    >
      <dl className="rental-settlement">
        <div>
          <dt>Cobranças da devolução</dt>
          <dd>{brl(settlement.closingChargesCents)}</dd>
        </div>
        <div>
          <dt>Débitos antes da caução</dt>
          <dd>{brl(settlement.openBalanceBeforeOffsetCents)}</dd>
        </div>
        <div>
          <dt>Caução paga</dt>
          <dd>{brl(settlement.depositPaidCents)}</dd>
        </div>
        <div>
          <dt>Caução compensada</dt>
          <dd>{brl(settlement.depositAppliedCents)}</dd>
        </div>
        <div>
          <dt>Caução retida</dt>
          <dd>{brl(settlement.depositRetainedCents)}</dd>
        </div>
        <div>
          <dt>Caução a devolver</dt>
          <dd>
            {brl(settlement.depositRefundCents)}
            {view.detail.deposit.refundStatus === "DONE" ? " · devolvida" : ""}
            {view.detail.deposit.refundStatus === "PENDING" ? " · pendente" : ""}
          </dd>
        </div>
        <div className="rental-settlement-total">
          <dt>Saldo do motorista</dt>
          <dd>{brl(view.detail.openBalanceCents)}</dd>
        </div>
      </dl>
      {settlement.warnings.length > 0 && (
        <ul className="rental-warnings">
          {settlement.warnings.map((warning) => (
            <li key={warning}>{warning}</li>
          ))}
        </ul>
      )}
    </Card>
  );
}

function GenerateButton({ agreementId }: { agreementId: string }) {
  const mutation = useRentalAction(agreementId);
  return (
    <Button
      variant="secondary"
      size="sm"
      disabled={mutation.isPending}
      onClick={() =>
        mutation.mutate({
          action: "generate-charges",
          payload: {},
          success: "Calendário semanal atualizado.",
        })
      }
    >
      <RefreshCw size={14} /> Gerar semanas agora
    </Button>
  );
}

export function VehicleRentalDetailPage() {
  const { id } = useParams();
  const query = useRentalOperation(id);

  if (query.isLoading) {
    return (
      <div className="query-state" role="status" aria-label="Carregando locação">
        <Skeleton className="detail-skeleton" />
      </div>
    );
  }
  if (query.error) {
    return (
      <div className="query-state query-error" role="alert">
        <CircleAlert size={20} aria-hidden="true" />
        <div>
          <strong>Não foi possível carregar a locação.</strong>
          <span>Tente novamente em alguns instantes.</span>
          <Link className="button button-secondary" to="/locacoes-veiculos">
            Voltar para locações
          </Link>
        </div>
      </div>
    );
  }
  const view = query.data;
  if (!view) {
    return (
      <div className="empty-state">
        <strong>Locação não encontrada</strong>
        <p>O contrato informado não existe, não é semanal ou não pertence a esta base.</p>
        <Link className="button button-secondary" to="/locacoes-veiculos">
          Voltar para locações
        </Link>
      </div>
    );
  }

  const canGenerate = ["AWAITING_DELIVERY", "ON_RENT"].includes(view.detail.operationalStatus);
  return (
    <div className="page-stack rental-page">
      <div className="page-heading-row">
        <Link className="back-link" to="/locacoes-veiculos">
          <ArrowLeft size={16} /> Locações
        </Link>
        <div className="rental-heading-actions">
          <GenerateContractButton agreementId={view.detail.id} kind="VEHICLE_RENTAL" />
          {canGenerate && <GenerateButton agreementId={view.detail.id} />}
        </div>
      </div>
      <RentalSummary detail={view.detail} />
      <div className="two-column rental-columns">
        <div className="page-stack">
          <RentalActionsCard key={view.detail.operationalStatus} view={view} />
          <SettlementCard view={view} />
          <RentalChargesCard agreementId={view.detail.id} charges={view.charges} />
          <RentalInspectionsCard agreementId={view.detail.id} inspections={view.inspections} />
          <RentalFinesCard agreementId={view.detail.id} fines={view.fines} swaps={view.swaps} />
        </div>
        <RentalTimelineCard events={view.timeline} />
      </div>
    </div>
  );
}
