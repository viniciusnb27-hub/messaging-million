import { CarFront, Lock, ShieldCheck, TriangleAlert } from "lucide-react";
import { Badge, Card } from "../ui";
import { StatusBadge } from "../StatusBadge";
import { leaseStatusLabel } from "../../lib/status-labels";
import {
  brl,
  dateBR,
  dateTimeBR,
  excessModeLabel,
  km,
  rentalDepositStatusLabel,
  rentalOperationalStatusLabel,
} from "./rental-labels";
import type { RentalDetail } from "./rental-types";

export function RentalSummary({ detail }: { detail: RentalDetail }) {
  return (
    <Card>
      <div className="rental-hero">
        <div className="rental-hero-icon" aria-hidden="true">
          <CarFront size={26} />
        </div>
        <div className="rental-hero-main">
          <span className="eyebrow">Locação semanal · {detail.number}</span>
          <h1>{detail.driver}</h1>
          <p className="muted-text">
            {detail.vehicle}
            {detail.plateMasked ? ` · placa ${detail.plateMasked}` : ""}
            {detail.rideHailingPlatform ? ` · ${detail.rideHailingPlatform}` : ""}
          </p>
          <div className="rental-badges">
            <StatusBadge status={rentalOperationalStatusLabel(detail.operationalStatus)} />
            <StatusBadge status={leaseStatusLabel(detail.agreementStatus)} />
            {detail.isBlocked ? (
              <Badge tone="danger">
                <Lock size={12} /> Bloqueado{" "}
                {detail.blockSource === "AUTOMATIC" ? "por atraso" : "manualmente"}
              </Badge>
            ) : (
              <Badge tone="success">
                <ShieldCheck size={12} /> Sem bloqueio
              </Badge>
            )}
          </div>
        </div>
      </div>

      {detail.isBlocked && (
        <div className="notice rental-block-notice" role="status">
          <TriangleAlert size={18} aria-hidden="true" />
          <div>
            <strong>Contrato bloqueado desde {dateTimeBR(detail.blockedAt)}</strong>
            <p>
              {detail.blockReason ?? "Sem motivo informado."} O bloqueio só marca o contrato;
              nenhuma ação é feita no veículo.
            </p>
          </div>
        </div>
      )}

      <dl className="rental-facts">
        <div>
          <dt>Valor semanal</dt>
          <dd>{brl(detail.weeklyAmountCents)}</dd>
        </div>
        <div>
          <dt>Saldo em aberto</dt>
          <dd>{brl(detail.openBalanceCents)}</dd>
        </div>
        <div>
          <dt>Em atraso</dt>
          <dd className={detail.daysLate > 0 ? "rental-danger" : undefined}>
            {brl(detail.overdueBalanceCents)}
            {detail.daysLate > 0 ? ` · ${detail.daysLate} dia(s)` : ""}
          </dd>
        </div>
        <div>
          <dt>Caução</dt>
          <dd>
            {brl(detail.deposit.paidCents)} de {brl(detail.deposit.amountCents)}{" "}
            <StatusBadge status={rentalDepositStatusLabel(detail.deposit.status)} />
          </dd>
        </div>
        <div>
          <dt>Início</dt>
          <dd>{dateBR(detail.startsAt)}</dd>
        </div>
        <div>
          <dt>Fim</dt>
          <dd>{detail.endsAt ? dateBR(detail.endsAt) : "Sem data de fim"}</dd>
        </div>
        <div>
          <dt>Km atual</dt>
          <dd>{km(detail.currentMileage)}</dd>
        </div>
        <div>
          <dt>Franquia</dt>
          <dd>
            {detail.mileageLimitPerPeriod == null
              ? "Km livre"
              : `${km(detail.mileageLimitPerPeriod)}/semana · ${brl(detail.excessMileageAmountCents)}/km`}
          </dd>
        </div>
        <div>
          <dt>Excedente</dt>
          <dd>{excessModeLabel(detail.excessMileageMode)}</dd>
        </div>
        <div>
          <dt>Calendário</dt>
          <dd>
            {detail.weeksAhead} semana(s) à frente · bloqueio após {detail.blockAfterDaysLate}{" "}
            dia(s)
          </dd>
        </div>
      </dl>
    </Card>
  );
}
