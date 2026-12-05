import { useCallback, useEffect, useRef, useState } from "react";
import { PatientSupportLink } from "@/components/patient/PatientFinanceSections";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import PatientSessionCart from "@/components/patient/PatientSessionCart";
import type { CatalogSpecialty } from "@/lib/eva/clinic-catalog";
import type { ClinicCatalogScope } from "@/lib/eva/clinic-client";
import {
  type PatientSessionPackageBuyResult,
  usePatientSessionCancel,
  usePatientSessionPackageContext,
  usePatientSessionPackageRefund,
  usePatientSessionSlotsConfirm,
} from "@/lib/patient-session-package-client";

function money(cents: number) {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

function day(value: string) {
  return new Intl.DateTimeFormat("pt-BR", {
    timeZone: "America/Sao_Paulo",
    dateStyle: "short",
  }).format(new Date(value));
}

function dayTime(value: string) {
  return new Intl.DateTimeFormat("pt-BR", {
    timeZone: "America/Sao_Paulo",
    dateStyle: "short",
    timeStyle: "short",
  }).format(new Date(value));
}

const sessionsLabel = (count: number) => `${count} ${count === 1 ? "sessão" : "sessões"}`;

const STATEMENT: Record<string, string> = {
  PURCHASE: "Compra",
  CONSUME: "Sessão confirmada",
  RESTORE: "Crédito de cancelamento",
  REFUND: "Reembolso pedido",
  EXPIRE: "Crédito vencido",
  REVERSAL: "Pagamento estornado",
};

const ERRORS: Record<string, string> = {
  patient_session_package_refund_unavailable:
    "Só dá para reembolsar crédito não agendado e dentro da validade.",
  patient_session_cancel_too_late:
    "Faltam menos de 24 horas para a sessão: o crédito não volta nesse prazo.",
  patient_session_not_cancelable: "Esta sessão não pode mais ser cancelada por aqui.",
};

const errorText = (error: unknown, fallback: string) =>
  ERRORS[error instanceof Error ? error.message : ""] ?? fallback;

const confirmedText = (outcome: { confirmed: number; lost: number; waiting: number }) =>
  [
    outcome.confirmed > 0 ? `${sessionsLabel(outcome.confirmed)} confirmada(s).` : "",
    outcome.lost > 0
      ? `${sessionsLabel(outcome.lost)} sem confirmação: se o horário saiu, o crédito fica no saldo para marcar outro.`
      : "",
    outcome.waiting > 0 ? `${sessionsLabel(outcome.waiting)} ainda em confirmação.` : "",
  ]
    .filter(Boolean)
    .join(" ");

/**
 * Sessões de Saúde mental (flag eva.clinic_session_package). Flag desligada: não mostra nada.
 * Ligada: saldo, carrinho com um horário por sessão e um PIX só, confirmação dos horários depois
 * do pagamento, cancelamento com 24 h e reembolso do que não foi agendado.
 */
export default function PatientSessionPackage({
  onBookNext,
  scope,
  beneficiaryClientId,
  specialties,
  usualDoctorFor,
}: {
  onBookNext: (specialtyName?: string | null) => void;
  scope?: ClinicCatalogScope;
  beneficiaryClientId?: string;
  specialties?: CatalogSpecialty[];
  usualDoctorFor?: (specialtyId: string) => string;
}) {
  const context = usePatientSessionPackageContext();
  const refund = usePatientSessionPackageRefund();
  const cancel = usePatientSessionCancel();
  const confirmSlots = usePatientSessionSlotsConfirm();
  const [result, setResult] = useState<PatientSessionPackageBuyResult | null>(null);
  const [refunding, setRefunding] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const data = context.data;
  const pendingSlots = data?.enabled ? data.pendingSlots : undefined;
  const pendingKey = pendingSlots?.map((item) => item.slotId).join(",") ?? "";
  const triedKey = useRef("");
  const { mutateAsync: confirm, isPending: confirming } = confirmSlots;

  const runConfirm = useCallback(
    async (slotIds: string[]) => {
      try {
        setMessage(confirmedText(await confirm(slotIds)));
      } catch {
        setMessage("Não foi possível confirmar agora. Tente de novo em instantes.");
      }
    },
    [confirm],
  );
  // PIX caiu: confirma os horários sozinho, uma vez por conjunto. Sair e voltar retoma daqui.
  useEffect(() => {
    if (!pendingKey || triedKey.current === pendingKey) return;
    triedKey.current = pendingKey;
    void runConfirm(pendingKey.split(","));
  }, [pendingKey, runConfirm]);

  if (!data || !data.enabled) return null;

  const open = data.packages.find((item) => item.status === "AWAITING_PAYMENT");
  // Enquanto há horário pago por confirmar, o crédito ainda tem destino: não oferece reembolso.
  const refundable = data.pendingSlots.length
    ? []
    : data.packages.filter(
        (item) => item.own && item.status === "PAID" && item.refundableCredits > 0,
      );
  const creditSpecialty = data.packages.find(
    (item) => item.status === "PAID" && item.availableCredits > 0 && item.specialtyName,
  )?.specialtyName;
  const nextExpiry = data.packages
    .filter((item) => item.status === "PAID" && item.availableCredits > 0 && item.expiresAt)
    .map((item) => item.expiresAt as string)
    .sort()[0];

  const created = (next: PatientSessionPackageBuyResult) => {
    setResult(next);
    setMessage(
      next.status === "DRAFT_PREPARED"
        ? "Pedido registrado. O PIX será liberado pela equipe."
        : "Pague o PIX. Depois do pagamento confirmamos seus horários com a clínica.",
    );
  };

  const askRefund = async (packageId: string, quantity: number) => {
    try {
      setMessage(null);
      const done = await refund.mutateAsync({ packageId, quantity });
      setRefunding(null);
      setMessage(`Reembolso de ${money(done.refundCents)} pedido. A equipe faz o estorno.`);
    } catch (error) {
      setMessage(errorText(error, "Não foi possível pedir o reembolso agora."));
    }
  };

  const cancelSession = async (requestId: string) => {
    try {
      setMessage(null);
      await cancel.mutateAsync(requestId);
      setMessage("Sessão cancelada. O crédito já voltou para o seu saldo.");
    } catch (error) {
      setMessage(errorText(error, "Não foi possível cancelar agora."));
    }
  };

  return (
    <section className="patient-card patient-session-package" aria-label="Sessões de Saúde mental">
      <h2>Sessões de Saúde mental</h2>
      <p>
        Saldo: <strong>{sessionsLabel(data.availableCredits)}</strong>
        {data.reservedCredits > 0 ? ` (mais ${data.reservedCredits} aguardando a clínica)` : null}
      </p>
      {nextExpiry ? <p className="patient-muted">Créditos válidos até {day(nextExpiry)}.</p> : null}
      {data.paymentReview ? (
        <>
          <p className="patient-muted">
            Um pagamento de sessões não fechou o valor ou chegou depois do prazo. A equipe vai
            conferir e devolver o dinheiro; nenhum crédito foi gerado.
          </p>
          <PatientSupportLink />
        </>
      ) : null}
      {data.pendingSlots.length > 0 ? (
        <div>
          <p>Pagamento confirmado. Horários a confirmar com a clínica:</p>
          <ul className="patient-list">
            {data.pendingSlots.map((item) => (
              <li key={item.slotId}>
                {item.date.split("-").reverse().join("/")} às {item.time}
              </li>
            ))}
          </ul>
          <button
            type="button"
            className="patient-button-secondary"
            disabled={confirming}
            onClick={() => void runConfirm(data.pendingSlots.map((item) => item.slotId))}
          >
            {confirming ? "Confirmando…" : "Confirmar horários"}
          </button>
        </div>
      ) : null}
      {data.availableCredits > 0 && data.pendingSlots.length === 0 ? (
        <button
          type="button"
          className="patient-button"
          onClick={() => onBookNext(creditSpecialty)}
        >
          Marcar próxima sessão
        </button>
      ) : null}

      {data.sessions.length > 0 ? (
        <ul
          className="patient-list patient-session-package-sessions"
          aria-label="Sessões marcadas com crédito"
        >
          {data.sessions.map((item) => (
            <li key={item.requestId}>
              <span>{dayTime(item.scheduledAt)}</span>
              {item.cancelable ? (
                <button
                  type="button"
                  className="patient-button-secondary"
                  disabled={cancel.isPending}
                  onClick={() => void cancelSession(item.requestId)}
                >
                  Cancelar para remarcar
                </button>
              ) : (
                <p className="patient-list-meta">
                  Menos de 24 horas: se não puder ir, o crédito é consumido.
                </p>
              )}
            </li>
          ))}
        </ul>
      ) : null}

      {open ? (
        <>
          <p>
            PIX de {sessionsLabel(open.sessions)}: <strong>{money(open.totalCents)}</strong>
          </p>
          {open.slots.length > 0 ? (
            <ul className="patient-list" aria-label="Horários escolhidos">
              {open.slots.map((item) => (
                <li key={`${item.date}-${item.time}`}>
                  {item.date.split("-").reverse().join("/")} às {item.time}
                </li>
              ))}
            </ul>
          ) : null}
          <PatientPixPayment
            pix={result?.packageId === open.packageId ? (result.pix ?? null) : null}
            paymentUrl={open.paymentUrl ?? result?.paymentUrl ?? null}
          />
          <button
            type="button"
            className="patient-button-secondary"
            disabled={context.isFetching}
            onClick={() => void context.refetch()}
          >
            Já paguei
          </button>
        </>
      ) : data.payable ? (
        <PatientSessionCart
          scope={scope}
          beneficiaryClientId={beneficiaryClientId}
          specialties={specialties}
          usualDoctorFor={usualDoctorFor ?? (() => "")}
          onCreated={created}
          onBookWithCredit={onBookNext}
        />
      ) : data.availableCredits === 0 && data.reason === "REQUIRES_PLAN" ? (
        <>
          <p className="patient-muted">Para comprar sessões é preciso ter um plano ativo.</p>
          <PatientSupportLink />
        </>
      ) : null}

      {refundable.map((item) =>
        refunding === item.packageId ? (
          <div key={item.packageId}>
            <p>
              Devolver {sessionsLabel(item.refundableCredits)} não agendadas por{" "}
              <strong>{money(item.refundableCredits * item.unitCents)}</strong>?
            </p>
            <button
              type="button"
              className="patient-button-secondary"
              disabled={refund.isPending}
              onClick={() => void askRefund(item.packageId, item.refundableCredits)}
            >
              Confirmar reembolso
            </button>
          </div>
        ) : (
          <button
            key={item.packageId}
            type="button"
            className="patient-button-secondary"
            onClick={() => setRefunding(item.packageId)}
          >
            Pedir reembolso do que não agendei
          </button>
        ),
      )}

      {data.statement.length > 0 ? (
        <details>
          <summary>Extrato de créditos</summary>
          <ul className="patient-list">
            {data.statement.map((item, index) => (
              <li key={`${item.createdAt}-${index}`}>
                {day(item.createdAt)}: {STATEMENT[item.kind] ?? item.kind} (
                {item.delta > 0 ? `+${item.delta}` : item.delta})
              </li>
            ))}
          </ul>
        </details>
      ) : null}
      {message ? <p role="status">{message}</p> : null}
    </section>
  );
}
