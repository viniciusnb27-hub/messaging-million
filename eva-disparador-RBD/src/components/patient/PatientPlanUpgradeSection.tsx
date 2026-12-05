import { useEffect, useState } from "react";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import {
  type PatientPlanUpgradeResult,
  usePatientPlanUpgrade,
  usePatientPlanUpgradeContext,
} from "@/lib/patient-plan-client";
import { PATIENT_PLAN_OPTIONS, type PatientPlanCode } from "@/lib/patient-plan-selection";
import { PLAN_UPGRADE_SECTION_ID, takePlanUpgradeFocus } from "@/lib/patient-plan-upgrade-focus";

function calendarDay(value: string) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  return match ? `${match[3]}/${match[2]}/${match[1]}` : value;
}

function money(cents: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

function planName(code: PatientPlanCode) {
  return PATIENT_PLAN_OPTIONS.find((option) => option.planCode === code)?.name ?? code;
}

const REASONS: Record<string, string> = {
  PAYMENT_REQUIRED: "Disponível depois do pagamento da mensalidade atual.",
  UPGRADE_PENDING: "Pague o PIX do upgrade já pedido antes de pedir outro.",
  SUBSCRIPTION_UNAVAILABLE: "Disponível quando a assinatura mensal estiver ativa.",
};

const ERRORS: Record<string, string> = {
  patient_plan_upgrade_quote_changed:
    "O valor mudou (virou o dia). Confira o novo valor e confirme de novo.",
  patient_plan_upgrade_pending: "Já existe um upgrade esperando o PIX. Pague esse primeiro.",
  patient_plan_upgrade_disabled: "O upgrade ainda não está disponível pelo portal.",
  patient_plan_upgrade_unavailable: "Este upgrade não está disponível agora.",
};

const SECTION_ID = PLAN_UPGRADE_SECTION_ID;

/**
 * Upgrade a qualquer momento: "quantas vidas a mais?" mostra o valor
 * proporcional dos dias que faltam no ciclo pago e o novo valor mensal. As
 * vagas novas abrem quando o PIX proporcional é pago. Diminuir o plano
 * continua só no próximo ciclo (PatientPlanChangeSection).
 */
export default function PatientPlanUpgradeSection({ contractId }: { contractId: string }) {
  const context = usePatientPlanUpgradeContext(contractId);
  const upgrade = usePatientPlanUpgrade(contractId);
  const [extraLives, setExtraLives] = useState(1);
  const [message, setMessage] = useState<string | null>(null);
  const [result, setResult] = useState<PatientPlanUpgradeResult | null>(null);
  const data = context.data;
  const visible = Boolean(data?.enabled && (data.pending || data.options.length > 0));
  useEffect(() => {
    if (visible && takePlanUpgradeFocus())
      document.getElementById(SECTION_ID)?.scrollIntoView({ behavior: "smooth", block: "start" });
  }, [visible]);
  if (!data || !data.enabled) return null;

  if (data.pending) {
    return (
      <div id={SECTION_ID} className="patient-plan-subsection" aria-label="Upgrade do plano">
        <h3>Upgrade do plano</h3>
        <p>
          Upgrade para {planName(data.pending.toPlanCode)} esperando o PIX de{" "}
          {money(data.pending.prorataCents)}. As vagas novas abrem assim que o pagamento for
          confirmado. Depois, a mensalidade passa a {money(data.pending.monthlyCents)}.
        </p>
        <PatientPixPayment
          pix={result?.upgradeId === data.pending.upgradeId ? result.pix : null}
          paymentUrl={data.pending.paymentUrl ?? result?.paymentUrl ?? null}
        />
        {!data.pending.paymentUrl && !result?.paymentUrl ? (
          <p className="patient-muted">O PIX está sendo gerado. Atualize em alguns instantes.</p>
        ) : null}
      </div>
    );
  }

  const options = data.options;
  if (options.length === 0) return null;
  const maxExtra = Math.max(...options.map((option) => option.totalLives - data.currentTotalLives));
  const wanted = Math.min(Math.max(extraLives, 1), maxExtra);
  const option = options.find((item) => item.totalLives === data.currentTotalLives + wanted);

  const confirm = async () => {
    if (!option?.allowed || option.prorataCents == null) return;
    try {
      setMessage(null);
      const created = await upgrade.mutateAsync({
        planCode: option.planCode,
        expectedProrataCents: option.prorataCents,
      });
      setResult(created);
      setMessage(
        created.status === "DRAFT_PREPARED"
          ? "Upgrade registrado. O PIX será liberado pela equipe."
          : "Upgrade pedido. Pague o PIX para abrir as vagas novas.",
      );
    } catch (error) {
      setMessage(
        ERRORS[error instanceof Error ? error.message : ""] ??
          "Não foi possível pedir o upgrade agora. Tente de novo em alguns minutos.",
      );
    }
  };

  return (
    <div id={SECTION_ID} className="patient-plan-subsection" aria-label="Upgrade do plano">
      <h3>Fazer upgrade: incluir mais vidas</h3>
      <label className="patient-plan-field">
        <span>Quantas vidas a mais?</span>
        <select
          value={wanted}
          onChange={(event) => {
            setExtraLives(Number(event.target.value));
            setMessage(null);
          }}
        >
          {Array.from({ length: maxExtra }, (_, index) => index + 1).map((count) => (
            <option key={count} value={count}>
              {count === 1 ? "1 vida" : `${count} vidas`}
            </option>
          ))}
        </select>
      </label>
      {option ? (
        <>
          <p>
            Novo plano: {planName(option.planCode)} ({option.totalLives}{" "}
            {option.totalLives === 1 ? "vida" : "vidas"}).
          </p>
          {option.allowed && option.prorataCents != null ? (
            <>
              <p>
                Pague agora {money(option.prorataCents)}: a diferença pelos dias que faltam até{" "}
                {data.cycleEnd ? calendarDay(data.cycleEnd) : "o fim do ciclo"}.
              </p>
              <p>
                Nos próximos meses: {money(option.monthlyCents)} por mês (hoje{" "}
                {money(data.currentMonthlyCents)}).
              </p>
              <button
                type="button"
                className="patient-button"
                disabled={upgrade.isPending}
                onClick={() => void confirm()}
              >
                {`Confirmar e gerar PIX de ${money(option.prorataCents)}`}
              </button>
            </>
          ) : (
            <p className="patient-muted">{option.reason ? REASONS[option.reason] : null}</p>
          )}
        </>
      ) : null}
      {result?.status === "CREATED" ? (
        <PatientPixPayment pix={result.pix} paymentUrl={result.paymentUrl} />
      ) : null}
      {message ? <p role="status">{message}</p> : null}
    </div>
  );
}
