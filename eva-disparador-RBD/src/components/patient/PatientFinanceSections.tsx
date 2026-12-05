import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import {
  acceptPatientPostpaidBilling,
  acceptPatientSalesProposal,
  confirmPatientCancellation,
  fetchPatientCancellationQuote,
  fetchPatientContractTerms,
  PatientContractError,
  type PatientCancellationFineReason,
  type PatientCancellationQuote,
  type PatientContractTerms,
  type PatientInstallment,
} from "@/lib/patient-contract-client";
import {
  fetchPatientSalesProposals,
  type PatientSalesProposal,
} from "@/lib/patient-sales-proposals-client";
import { formatCpf } from "@/lib/patient-document-format";
import {
  addPatientPostpaidLife,
  fetchPatientPostpaidLives,
  removePatientPostpaidLife,
  type PatientPostpaidLives,
} from "@/lib/patient-postpaid-lives-client";
import {
  isSafePatientPaymentUrl,
  type PatientPix,
  usePatientPlanResume,
} from "@/lib/patient-plan-client";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import { PATIENT_PLAN_OPTIONS } from "@/lib/patient-plan-selection";
import { checkDependentContact, dependentContactMessage } from "@/lib/dependent-contact";
import { formatPatientPhone, patientPhoneDigits } from "@/lib/patient-phone-format";
import { PATIENT_TERMS_OF_USE_PATH } from "@/lib/patient-terms-of-use";
import {
  MOBIMEDICAL_PLAN_SUPPORT_URL,
  PATIENT_PIX_PENDING_MESSAGE,
} from "@/lib/mobimedical-contact";

export function PatientSupportLink({ children = "Falar com a equipe no WhatsApp" }) {
  return (
    <a
      className="patient-button-secondary"
      href={MOBIMEDICAL_PLAN_SUPPORT_URL}
      target="_blank"
      rel="noreferrer"
    >
      {children}
    </a>
  );
}

/**
 * Owner, 2026-10-17: the patient may cancel in the portal. Eva cancels the
 * Asaas subscription itself (20261019160000); while the checkout permit is
 * off that provider cancel stays pending. VITE_PATIENT_PLAN_CANCEL_ENABLED=false
 * hides the confirm button again. The fine preview is always shown.
 */
export const PATIENT_PLAN_CANCEL_ENABLED =
  String(import.meta.env.VITE_PATIENT_PLAN_CANCEL_ENABLED ?? "true").trim() !== "false";

const FIDELITY_NOTICE =
  "Plano mensal com fidelidade de 12 meses. Se cancelar antes do fim, há multa de 30% sobre a mensalidade dos meses restantes. Pessoa física pode desistir em até 7 dias da ativação, sem multa e com devolução do valor pago.";

function money(cents: number | null | undefined) {
  if (typeof cents !== "number") return "—";
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

function day(value: string | null | undefined) {
  if (!value) return "—";
  const dateOnly = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (dateOnly) return `${dateOnly[3]}/${dateOnly[2]}/${dateOnly[1]}`;
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime())
    ? value
    : new Intl.DateTimeFormat("pt-BR", {
        dateStyle: "short",
        timeZone: "America/Sao_Paulo",
      }).format(parsed);
}

function month(value: string) {
  const match = /^(\d{4})-(\d{2})/.exec(value);
  if (!match) return value;
  return new Intl.DateTimeFormat("pt-BR", {
    month: "long",
    year: "numeric",
    timeZone: "UTC",
  }).format(new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, 15)));
}

function planName(planCode: string | null | undefined, lives?: number | null) {
  const known = PATIENT_PLAN_OPTIONS.find((item) => item.planCode === planCode);
  if (known) return known.name;
  if (planCode?.startsWith("COMPANY"))
    return lives ? `Empresa ${lives} ${lives === 1 ? "vida" : "vidas"}` : "Plano empresa";
  return "Plano MobiMedical";
}

const INSTALLMENT_STATUS: Record<PatientInstallment["status"], string> = {
  pending: "Em aberto",
  overdue: "Vencida",
  partial: "Paga em parte",
  paid: "Paga",
  cancelled: "Cancelada",
  refunded: "Estornada",
};

const INSTALLMENT_TONE: Record<
  PatientInstallment["status"],
  "success" | "warning" | "danger" | "neutral"
> = {
  pending: "warning",
  overdue: "danger",
  partial: "warning",
  paid: "success",
  cancelled: "neutral",
  refunded: "neutral",
};

const FINE_REASON: Record<PatientCancellationFineReason, string> = {
  NO_FIDELITY: "Sem multa: este plano não tem fidelidade.",
  FIDELITY_COMPLETED: "Sem multa: a fidelidade de 12 meses já foi cumprida.",
  WITHDRAWAL_PERIOD: "Sem multa: desistência no prazo de 7 dias, com devolução do valor pago.",
  LAST_CYCLE: "Sem multa: você já está no último mês da fidelidade.",
  EARLY_CANCELLATION: "Multa de 30% sobre a mensalidade dos meses restantes da fidelidade.",
};

// CDC art. 49: the server ends access at once and opens a refund for the team
// (20261019230400); there is no automatic refund, so say who acts next.
const WITHDRAWAL_DONE =
  "Desistência registrada, sem multa. O acesso, inclusive dos dependentes, terminou agora e o valor pago será devolvido. A equipe MobiMedical entra em contato para a devolução.";

function errorCode(error: unknown) {
  return error instanceof PatientContractError
    ? error.code
    : error instanceof Error
      ? error.message
      : "patient_operation_failed";
}

export function usePatientSalesProposals(enabled = true) {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-patient-sales-proposals", user?.id],
    enabled: enabled && Boolean(user?.id),
    retry: false,
    queryFn: fetchPatientSalesProposals,
  });
}

export function usePatientContractTerms(enabled = true) {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-patient-contract-terms", user?.id],
    enabled: enabled && Boolean(user?.id),
    retry: false,
    queryFn: fetchPatientContractTerms,
  });
}

function useFinanceRefresh() {
  const queryClient = useQueryClient();
  const { user } = useAuth();
  return () => {
    for (const key of [
      "eva-patient-sales-proposals",
      "eva-patient-contract-terms",
      "eva-patient-plan-context",
    ])
      void queryClient.invalidateQueries({ queryKey: [key, user?.id] });
  };
}

function ProposalCard({ proposal }: { proposal: PatientSalesProposal }) {
  const resume = usePatientPlanResume();
  const refresh = useFinanceRefresh();
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [paymentUrl, setPaymentUrl] = useState<string | null>(null);
  const [pix, setPix] = useState<PatientPix | null>(null);
  // Only a successful accept locks the form; after an error the patient can retry.
  const [accepted, setAccepted] = useState(false);
  const [pixPending, setPixPending] = useState(false);
  const company = proposal.customerKind === "COMPANY";
  const postpaid = proposal.billingMode === "POSTPAID";

  const accept = async () => {
    if (busy || !consent) return;
    setBusy(true);
    setMessage(null);
    try {
      const result = await acceptPatientSalesProposal(proposal.proposalId);
      setAccepted(true);
      if (result.next === "PAY") {
        try {
          const payment = await resume.mutateAsync(result.contractId);
          if (payment.status === "CREATED" && isSafePatientPaymentUrl(payment.paymentUrl)) {
            setPaymentUrl(payment.paymentUrl);
            setPix(payment.pix ?? null);
            setMessage("Proposta aceita. Pague com PIX para ativar o plano.");
          } else if (payment.status === "UNKNOWN" || payment.status === "IN_PROGRESS") {
            setMessage(
              "Proposta aceita. Seu pagamento está em verificação; aguarde a confirmação.",
            );
          } else {
            setPixPending(true);
            setMessage(`Proposta aceita. ${PATIENT_PIX_PENDING_MESSAGE}`);
          }
        } catch {
          setMessage("Proposta aceita. Abra Meu plano para consultar o pagamento.");
        }
      } else if (result.next === "ACCEPT_BILLING") {
        setMessage("Proposta aceita. Agora autorize o faturamento mensal em Faturas.");
      } else {
        setMessage("Proposta aceita.");
      }
      refresh();
    } catch (error) {
      const code = errorCode(error);
      setMessage(
        code === "terms_version_changed" || code === "patient_terms_version_mismatch"
          ? "Os Termos de Uso mudaram. Atualize a página para ler e aceitar a nova versão."
          : code === "patient_terms_acceptance_required"
            ? "Antes de aceitar, leia e aceite os Termos de Uso. Atualize a página para vê-los."
            : code === "patient_plan_existing_contract_review_required" ||
                code === "patient_plan_customer_conflict"
              ? "Você já tem um pedido de plano em andamento. Fale com o consultor que enviou a proposta para ajustar."
              : code.startsWith("sales_proposal_")
                ? "Esta proposta não pode mais ser aceita (ela mudou, venceu ou já foi aceita). Peça ao consultor uma nova proposta."
                : code === "operation_denied" || code === "patient_proposal_access_denied"
                  ? "Não foi possível aceitar esta proposta neste acesso. Fale com o consultor que a enviou."
                  : "Não foi possível aceitar a proposta agora. Tente novamente em instantes.",
      );
    } finally {
      setBusy(false);
    }
  };

  return (
    <article className="patient-card patient-proposal" aria-label="Proposta do consultor">
      <p className="patient-eyebrow">
        {proposal.sellerFirstName
          ? `Proposta de ${proposal.sellerFirstName}`
          : "Proposta do consultor"}
        {proposal.createdAt ? ` · ${day(proposal.createdAt)}` : ""}
      </p>
      <h3>{planName(proposal.planCode, proposal.lives)}</h3>
      <p className="patient-finance-price">{money(proposal.monthlyAmountCents)} por mês</p>
      <ul className="patient-finance-facts">
        <li>
          {proposal.lives} {proposal.lives === 1 ? "vida" : "vidas"}
          {/* Tabela por faixa (Empresa, 29/10): o mensal não é vidas × valor; "por vida" só quando é. */}
          {company &&
          proposal.lives > 1 &&
          proposal.unitAmountCents * proposal.lives === proposal.monthlyAmountCents
            ? ` · ${money(proposal.unitAmountCents)} por vida`
            : ""}
        </li>
        {company && proposal.companyLegalName ? (
          <li>
            {proposal.companyLegalName}
            {proposal.companyCnpjMasked ? ` · CNPJ ${proposal.companyCnpjMasked}` : ""}
          </li>
        ) : null}
        <li>
          {postpaid
            ? "Faturamento mensal: cada mês de uso vence no 5º dia útil do mês seguinte."
            : "Pagamento por PIX; o plano é ativado na confirmação do pagamento."}
        </li>
        {proposal.nr1Interest ? (
          <li>NR-1: em breve (interesse registrado, sem cobrança).</li>
        ) : null}
        {proposal.status === "SENT" ? <li>Válida até {day(proposal.validUntil)}.</li> : null}
      </ul>
      <p className="patient-muted">{FIDELITY_NOTICE}</p>
      {proposal.status === "ACCEPTED" ? (
        <p role="status">
          {postpaid
            ? "Proposta aceita. Falta autorizar o faturamento em Faturas."
            : "Proposta aceita. A cobertura começa após a confirmação do pagamento em Meu plano. Se o PIX ainda não aparece lá, chame a equipe MobiMedical no WhatsApp."}
        </p>
      ) : paymentUrl ? null : (
        <div className="patient-finance-actions">
          <label className="patient-finance-consent">
            <input
              type="checkbox"
              checked={consent}
              disabled={busy || accepted}
              onChange={(event) => setConsent(event.target.checked)}
            />
            <span>
              Li a proposta e aceito os{" "}
              <a href={PATIENT_TERMS_OF_USE_PATH} target="_blank" rel="noreferrer">
                Termos de Uso
              </a>
              , incluindo a fidelidade de 12 meses e a multa por cancelamento antecipado.
            </span>
          </label>
          <button
            type="button"
            className="patient-button"
            disabled={!consent || busy || accepted}
            onClick={() => void accept()}
          >
            {busy ? "Aceitando…" : postpaid ? "Aceitar proposta" : "Aceitar e pagar"}
          </button>
        </div>
      )}
      {message ? <p role="status">{message}</p> : null}
      {paymentUrl ? (
        <PatientPixPayment
          pix={pix}
          paymentUrl={paymentUrl}
          amount={money(proposal.monthlyAmountCents)}
        />
      ) : null}
      {pixPending || (proposal.status === "ACCEPTED" && !postpaid) ? <PatientSupportLink /> : null}
    </article>
  );
}

/** A failed read must not hide the section: the patient would lose the way to pay or cancel. */
function SectionLoadError({ what, onRetry }: { what: string; onRetry: () => void }) {
  return (
    <div className="patient-notice patient-notice-error patient-notice-stack" role="alert">
      <p>Não foi possível carregar {what}. Confira a internet e tente de novo.</p>
      <button type="button" className="patient-button-secondary" onClick={onRetry}>
        Tentar novamente
      </button>
      <PatientSupportLink />
    </div>
  );
}

/** "Propostas para você": proposals the seller pre-assembled for this CPF. */
export function PatientProposalsSection() {
  const proposals = usePatientSalesProposals();
  const list = proposals.data ?? [];
  if (proposals.isError)
    return <SectionLoadError what="suas propostas" onRetry={() => void proposals.refetch()} />;
  if (!list.length) return null;
  return (
    <section className="patient-finance-group" aria-labelledby="patient-proposals-title">
      <h2 id="patient-proposals-title" className="patient-finance-heading">
        Propostas para você
      </h2>
      {list.map((proposal) => (
        <ProposalCard key={proposal.proposalId} proposal={proposal} />
      ))}
    </section>
  );
}

function CancellationPreview({
  contract,
  cancelEnabled,
}: {
  contract: PatientContractTerms;
  cancelEnabled: boolean;
}) {
  const refresh = useFinanceRefresh();
  const [quote, setQuote] = useState<PatientCancellationQuote | null>(null);
  const [loading, setLoading] = useState(false);
  const [confirmed, setConfirmed] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);

  const loadQuote = async (note?: string) => {
    setLoading(true);
    setMessage(null);
    try {
      const next = await fetchPatientCancellationQuote(contract.contractId);
      setQuote(next);
      setConfirmed(false);
      setFailed(!next);
      if (!next) setMessage("Não foi possível calcular as condições agora.");
      else if (note) setMessage(note);
    } catch {
      setFailed(true);
      setMessage("Não foi possível calcular as condições agora.");
    } finally {
      setLoading(false);
    }
  };

  const cancel = async () => {
    if (!quote || !confirmed || loading) return;
    setLoading(true);
    try {
      const result = await confirmPatientCancellation(quote);
      setQuote(null);
      setFailed(false);
      setMessage(
        contract.status === "draft"
          ? "Pedido cancelado. Nenhum valor foi cobrado."
          : result.fineReason === "WITHDRAWAL_PERIOD"
            ? WITHDRAWAL_DONE
            : (contract.billingMode === "POSTPAID"
                ? `Plano cancelado. O acesso das vidas continua até ${day(result.accessUntil)}.`
                : "Plano cancelado. O acesso, inclusive dos dependentes, terminou agora.") +
              (result.fineCents > 0
                ? ` A multa de ${money(result.fineCents)} aparece em Faturas para pagamento por PIX.`
                : ""),
      );
      refresh();
    } catch (error) {
      if (errorCode(error) === "quote_changed") {
        setLoading(false);
        await loadQuote("Os valores mudaram desde a consulta. Confira as novas condições.");
        return;
      }
      const code = errorCode(error);
      setMessage(
        code === "patient_plan_not_cancellable"
          ? "Este plano não pode ser cancelado por aqui: ele já foi cancelado ou é pago pela empresa. Atualize a página e, se precisar, fale com a equipe."
          : code === "patient_contract_access_denied" || code === "operation_denied"
            ? "Só o titular do plano pode cancelar, entrando com o próprio CPF."
            : "Não foi possível cancelar agora. Tente novamente ou fale com a equipe.",
      );
      setFailed(true);
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="patient-cancel-preview">
      {!quote ? (
        <button
          type="button"
          className="patient-button-secondary"
          disabled={loading}
          onClick={() => void loadQuote()}
        >
          {loading ? "Calculando…" : "Ver condições de cancelamento"}
        </button>
      ) : (
        <div aria-label="Condições de cancelamento">
          <h4>Se cancelar hoje</h4>
          <p>
            {contract.status === "draft"
              ? "Sem multa: o primeiro pagamento ainda não foi confirmado."
              : FINE_REASON[quote.fineReason]}
          </p>
          <ul className="patient-finance-facts">
            {contract.status === "draft" || quote.fineReason === "WITHDRAWAL_PERIOD" ? null : (
              <li>
                Meses usados: {quote.monthsUsed}; meses restantes: {quote.remainingMonths}
              </li>
            )}
            {quote.fidelityEndsOn &&
            contract.status !== "draft" &&
            quote.fineReason !== "WITHDRAWAL_PERIOD" ? (
              <li>Fidelidade até {day(quote.fidelityEndsOn)}</li>
            ) : null}
            <li>
              Multa: <strong>{money(quote.fineCents)}</strong>
            </li>
            <li>
              {contract.status === "draft"
                ? "Cancelar agora só desiste deste pedido. Nada foi cobrado."
                : quote.fineReason === "WITHDRAWAL_PERIOD"
                  ? "Desistência em até 7 dias: o acesso, inclusive dos dependentes, termina na hora e o valor pago é devolvido. A equipe MobiMedical entra em contato para a devolução."
                  : contract.status === "suspended"
                    ? "O plano está suspenso por falta de pagamento. Cancelar encerra o contrato."
                    : contract.billingMode === "POSTPAID"
                      ? "O acesso das vidas continua até o fim do mês atual, que ainda será faturado."
                      : "O acesso, inclusive dos dependentes, termina na hora do cancelamento. Não há devolução do mês já pago."}
            </li>
          </ul>
          {cancelEnabled ? (
            <>
              <label className="patient-finance-consent">
                <input
                  type="checkbox"
                  checked={confirmed}
                  disabled={loading}
                  onChange={(event) => setConfirmed(event.target.checked)}
                />
                <span>Entendi as condições e quero cancelar o plano.</span>
              </label>
              <button
                type="button"
                className="patient-button"
                disabled={!confirmed || loading}
                onClick={() => void cancel()}
              >
                {loading ? "Cancelando…" : "Confirmar cancelamento"}
              </button>
            </>
          ) : (
            <>
              <p className="patient-muted">Para cancelar, fale com a equipe MobiMedical.</p>
              <PatientSupportLink />
            </>
          )}
        </div>
      )}
      {message ? <p role="status">{message}</p> : null}
      {failed ? <PatientSupportLink /> : null}
    </div>
  );
}

/** Fidelity, cancellation status and the fine preview of each bought contract. */
export function PatientContractsSection({
  cancelEnabled = PATIENT_PLAN_CANCEL_ENABLED,
}: {
  cancelEnabled?: boolean;
}) {
  const terms = usePatientContractTerms();
  const contracts = terms.data ?? [];
  // Faturas and Vidas read the same query; only this section reports the failure.
  if (terms.isError)
    return (
      <SectionLoadError what="seus contratos e faturas" onRetry={() => void terms.refetch()} />
    );
  if (!contracts.length) return null;
  return (
    <>
      {contracts.map((contract) => {
        const cancelled = contract.cancellation;
        return (
          <article
            key={contract.contractId}
            className="patient-card"
            aria-label={`Contrato ${planName(contract.planCode, contract.livesCount)}`}
          >
            <h3>
              {planName(contract.planCode, contract.livesCount)}
              {contract.billingMode === "POSTPAID" ? " · faturamento mensal" : ""}
            </h3>
            <ul className="patient-finance-facts">
              {contract.livesCount ? (
                <li>
                  {contract.livesCount} {contract.livesCount === 1 ? "vida" : "vidas"} ·{" "}
                  {money(contract.monthlyAmountCents)} por mês
                </li>
              ) : null}
              {contract.fidelityStartsOn && contract.fidelityEndsOn ? (
                <li>
                  Fidelidade de {contract.fidelityMonths ?? 12} meses: de{" "}
                  {day(contract.fidelityStartsOn)} até {day(contract.fidelityEndsOn)}
                </li>
              ) : !cancelled ? (
                <li>
                  A fidelidade de 12 meses começa{" "}
                  {contract.billingMode === "POSTPAID"
                    ? "no aceite do faturamento."
                    : "na confirmação do primeiro pagamento."}
                </li>
              ) : null}
            </ul>
            {cancelled ? (
              <div role="status">
                {cancelled.fineReason === "WITHDRAWAL_PERIOD" ? (
                  <p>
                    Desistência registrada em {day(cancelled.cancelledAt)}, sem multa. O acesso
                    terminou nesse dia e o valor pago será devolvido; a equipe MobiMedical entra em
                    contato.
                  </p>
                ) : (
                  <>
                    <p>
                      Plano cancelado em {day(cancelled.cancelledAt)}.{" "}
                      {contract.billingMode === "POSTPAID"
                        ? `Acesso das vidas até ${day(cancelled.accessUntil)}.`
                        : "O acesso terminou nesse dia."}
                    </p>
                    <p className="patient-muted">
                      {FINE_REASON[cancelled.fineReason]}
                      {cancelled.fineCents > 0 ? ` Multa: ${money(cancelled.fineCents)}.` : ""}
                    </p>
                  </>
                )}
              </div>
            ) : contract.status === "active" ||
              contract.status === "suspended" ||
              // A plan chosen but never paid must be undoable, or the patient can
              // neither pay another plan nor leave this one.
              contract.status === "draft" ? (
              <CancellationPreview contract={contract} cancelEnabled={cancelEnabled} />
            ) : null}
          </article>
        );
      })}
    </>
  );
}

function BillingAcceptance({ contract }: { contract: PatientContractTerms }) {
  const refresh = useFinanceRefresh();
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [done, setDone] = useState(false);
  const accept = async () => {
    if (!consent || busy) return;
    setBusy(true);
    setMessage(null);
    try {
      const result = await acceptPatientPostpaidBilling(contract.contractId);
      setDone(true);
      setMessage(
        `Faturamento autorizado. A primeira fatura, de ${money(result.firstInvoice.amountCents)}, vence em ${day(result.firstInvoice.dueDate)}.`,
      );
      refresh();
    } catch (error) {
      setMessage(
        (
          {
            terms_version_changed:
              "Os Termos de Uso mudaram. Atualize a página para ler e aceitar a nova versão.",
            patient_terms_acceptance_required:
              "Antes de autorizar, leia e aceite os Termos de Uso. Atualize a página para vê-los.",
            patient_postpaid_billing_not_acceptable:
              "Este contrato não está mais aguardando aceite: ele já foi autorizado ou foi encerrado. Atualize a página.",
            patient_contract_access_denied:
              "Este acesso não pode autorizar o faturamento desta empresa. Quem aceitou a proposta deve entrar com o próprio CPF.",
            operation_denied:
              "Este acesso não pode autorizar o faturamento desta empresa. Quem aceitou a proposta deve entrar com o próprio CPF.",
          } as Record<string, string>
        )[errorCode(error)] ??
          "Não foi possível registrar o aceite agora. Tente novamente em instantes.",
      );
    } finally {
      setBusy(false);
    }
  };
  return (
    <article className="patient-card" aria-label="Aceite de faturamento">
      <h3>Aceite de faturamento</h3>
      <p>
        {planName(contract.planCode, contract.livesCount)}: {money(contract.monthlyAmountCents)} por
        mês
        {contract.livesCount && !contract.planCode?.startsWith("COMPANY")
          ? ` para ${contract.livesCount} ${contract.livesCount === 1 ? "vida" : "vidas"}`
          : ""}
        . Cada mês de uso vence no 5º dia útil do mês seguinte.
      </p>
      <p className="patient-muted">{FIDELITY_NOTICE}</p>
      <label className="patient-finance-consent">
        <input
          type="checkbox"
          checked={consent}
          disabled={busy || done}
          onChange={(event) => setConsent(event.target.checked)}
        />
        <span>
          Autorizo o faturamento mensal desta empresa conforme os{" "}
          <a href={PATIENT_TERMS_OF_USE_PATH} target="_blank" rel="noreferrer">
            Termos de Uso
          </a>
          .
        </span>
      </label>
      <button
        type="button"
        className="patient-button"
        disabled={!consent || busy || done}
        onClick={() => void accept()}
      >
        {busy ? "Registrando…" : "Aceitar faturamento"}
      </button>
      {message ? <p role="status">{message}</p> : null}
    </article>
  );
}

const open = (invoice: PatientInstallment) =>
  invoice.status === "pending" || invoice.status === "overdue";
// The database only returns an Asaas link while the installment is open;
// check both again here before showing a payment button.
const payable = (
  invoice: PatientInstallment,
): invoice is PatientInstallment & { paymentUrl: string } =>
  open(invoice) && isSafePatientPaymentUrl(invoice.paymentUrl);

/** "Faturas": post-paid billing acceptance, invoices and a cancellation fine. */
export function PatientInvoicesSection() {
  const terms = usePatientContractTerms();
  const contracts = terms.data ?? [];
  const pendingAcceptance = contracts.filter(
    (contract) =>
      contract.billingMode === "POSTPAID" &&
      contract.billingAcceptanceRequired &&
      !contract.cancellation,
  );
  const rows = contracts.flatMap((contract) => [
    ...contract.invoices.map((invoice) => ({
      key: invoice.installmentId,
      label: `Uso de ${month(invoice.usageMonth)}`,
      invoice,
    })),
    ...(contract.cancellation?.fineInstallment
      ? [
          {
            key: contract.cancellation.fineInstallment.installmentId,
            label: "Multa de cancelamento",
            invoice: contract.cancellation.fineInstallment,
          },
        ]
      : []),
  ]);
  if (!pendingAcceptance.length && !rows.length) return null;
  return (
    <section className="patient-finance-group" aria-labelledby="patient-invoices-title">
      <h2 id="patient-invoices-title" className="patient-finance-heading">
        Faturas
      </h2>
      {pendingAcceptance.map((contract) => (
        <BillingAcceptance key={contract.contractId} contract={contract} />
      ))}
      {rows.length ? (
        <article className="patient-card" aria-label="Lista de faturas">
          <ul className="patient-invoice-list">
            {rows.map(({ key, label, invoice }) => (
              <li key={key}>
                <span>
                  <strong>{label}</strong>
                  <small>Vencimento {day(invoice.dueDate)}</small>
                </span>
                <span className="patient-invoice-meta">
                  <strong>{money(invoice.amountCents)}</strong>
                  <span className="patient-chip" data-tone={INSTALLMENT_TONE[invoice.status]}>
                    {INSTALLMENT_STATUS[invoice.status]}
                  </span>
                </span>
                {payable(invoice) ? (
                  <a
                    className="patient-button"
                    href={invoice.paymentUrl}
                    target="_blank"
                    rel="noreferrer"
                    aria-label={`Pagar PIX: ${label}`}
                  >
                    Pagar PIX
                  </a>
                ) : null}
              </li>
            ))}
          </ul>
          {rows.some(({ invoice }) => open(invoice) && !payable(invoice)) ? (
            <p className="patient-muted">
              O PIX de cada fatura aparece aqui quando a cobrança for emitida. Se uma fatura estiver
              perto de vencer sem o botão Pagar PIX, chame a equipe MobiMedical no WhatsApp.
            </p>
          ) : null}
        </article>
      ) : null}
    </section>
  );
}

function usePatientPostpaidLives(contractId: string) {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-patient-postpaid-lives", user?.id, contractId],
    enabled: Boolean(user?.id),
    retry: false,
    queryFn: () => fetchPatientPostpaidLives(contractId),
  });
}

function CompanyLivesCard({ contract }: { contract: PatientContractTerms }) {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  const roster = usePatientPostpaidLives(contract.contractId);
  const [cpf, setCpf] = useState("");
  const [phone, setPhone] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [confirmingId, setConfirmingId] = useState<string | null>(null);

  const data = roster.data;
  if (!data) return null;
  const full = data.livesUsed >= data.livesCount;

  const save = (next: PatientPostpaidLives) =>
    queryClient.setQueryData(["eva-patient-postpaid-lives", user?.id, contract.contractId], next);

  const add = async () => {
    if (busy) return;
    // Cada vida exige CPF válido e celular (pode ser o mesmo da empresa).
    const contact = checkDependentContact(cpf, phone);
    if (!contact.ok) {
      setMessage(contact.message);
      return;
    }
    setBusy(true);
    setMessage(null);
    try {
      save(await addPatientPostpaidLife(contract.contractId, contact.cpf, contact.phone));
      setCpf("");
      setPhone("");
      setMessage("Vida adicionada. A pessoa libera o acesso entrando no portal com o próprio CPF.");
    } catch (error) {
      setMessage(
        dependentContactMessage(errorCode(error)) ??
          (
            {
              patient_postpaid_lives_full:
                "Todas as vidas do contrato já estão preenchidas. Remova uma vida ou fale com o consultor para aumentar o contrato.",
              patient_postpaid_lives_closed:
                "A lista de vidas está fechada: o faturamento ainda não foi autorizado ou o contrato foi encerrado.",
              patient_postpaid_life_cpf_invalid:
                "Confira o CPF: ele precisa ter 11 números válidos.",
              operation_denied:
                "Não foi possível adicionar esta vida. Confira se ainda há vagas no contrato e se o CPF já não está na lista.",
            } as Record<string, string>
          )[errorCode(error)] ??
          "Não foi possível adicionar agora. Tente novamente em instantes.",
      );
    } finally {
      setBusy(false);
    }
  };

  const remove = async (lifeId: string) => {
    if (busy) return;
    setBusy(true);
    setMessage(null);
    try {
      save(await removePatientPostpaidLife(contract.contractId, lifeId));
      setMessage("Vida removida. Essa pessoa não tem mais acesso ao Pronto Atendimento.");
    } catch {
      setMessage("Não foi possível remover agora. Tente novamente em instantes.");
    } finally {
      setConfirmingId(null);
      setBusy(false);
    }
  };

  return (
    <article
      className="patient-card"
      aria-label={`Vidas de ${planName(contract.planCode, contract.livesCount)}`}
    >
      <h3>{planName(contract.planCode, contract.livesCount)}</h3>
      <p className="patient-finance-price">
        {data.livesUsed} de {data.livesCount} {data.livesCount === 1 ? "vida" : "vidas"}
      </p>
      {data.lives.length ? (
        <ul className="patient-invoice-list" aria-label="Vidas cadastradas">
          {data.lives.map((life) => (
            <li key={life.lifeId}>
              <span>
                <strong>CPF {life.cpfMasked}</strong>
                <small>
                  {life.linked ? "Vinculada: já entrou no portal" : "Aguardando o primeiro acesso"}
                </small>
              </span>
              {confirmingId === life.lifeId ? (
                <span className="patient-lives-confirm" role="group" aria-label="Confirmar remoção">
                  <span>Remover esta vida? Ela perde o acesso ao Pronto Atendimento.</span>
                  <button
                    type="button"
                    className="patient-button"
                    disabled={busy}
                    onClick={() => void remove(life.lifeId)}
                  >
                    {busy ? "Removendo…" : "Confirmar remoção"}
                  </button>
                  <button
                    type="button"
                    className="patient-button-secondary"
                    disabled={busy}
                    onClick={() => setConfirmingId(null)}
                  >
                    Manter
                  </button>
                </span>
              ) : (
                <button
                  type="button"
                  className="patient-button-secondary"
                  disabled={busy}
                  aria-label={`Remover CPF ${life.cpfMasked}`}
                  onClick={() => {
                    setMessage(null);
                    setConfirmingId(life.lifeId);
                  }}
                >
                  Remover
                </button>
              )}
            </li>
          ))}
        </ul>
      ) : (
        <p className="patient-muted">Nenhuma vida cadastrada ainda.</p>
      )}
      {!data.open ? (
        <p className="patient-muted">Este contrato não aceita novas vidas.</p>
      ) : full ? (
        <p className="patient-muted">
          Todas as vidas do contrato estão em uso. Para incluir outra pessoa, remova uma vida ou
          fale com seu consultor.
        </p>
      ) : (
        <form
          className="patient-finance-actions"
          noValidate
          onSubmit={(event) => {
            event.preventDefault();
            void add();
          }}
        >
          <label className="patient-lives-field">
            <span>CPF da pessoa</span>
            <input
              inputMode="numeric"
              autoComplete="off"
              placeholder="000.000.000-00"
              required
              aria-required
              value={cpf}
              disabled={busy}
              onChange={(event) => setCpf(formatCpf(event.target.value))}
            />
          </label>
          <label className="patient-lives-field">
            <span>Celular da pessoa</span>
            <input
              type="tel"
              inputMode="tel"
              autoComplete="off"
              placeholder="(00) 90000-0000"
              required
              aria-required
              value={formatPatientPhone(phone)}
              disabled={busy}
              onChange={(event) => setPhone(patientPhoneDigits(event.target.value))}
            />
          </label>
          <button type="submit" className="patient-button" disabled={busy || !cpf}>
            {busy ? "Adicionando…" : "Adicionar vida"}
          </button>
        </form>
      )}
      {message ? <p role="status">{message}</p> : null}
    </article>
  );
}

/** "Vidas da empresa": the company of an accepted post-paid contract lists its people. */
export function PatientCompanyLivesSection() {
  const terms = usePatientContractTerms();
  const contracts = (terms.data ?? []).filter(
    (contract) => contract.billingMode === "POSTPAID" && Boolean(contract.billingAcceptedAt),
  );
  if (!contracts.length) return null;
  return (
    <section className="patient-finance-group" aria-labelledby="patient-company-lives-title">
      <h2 id="patient-company-lives-title" className="patient-finance-heading">
        Vidas da empresa
      </h2>
      <p className="patient-muted">
        Cadastre o CPF de cada pessoa coberta. Ela libera o próprio acesso entrando no portal com
        esse CPF.
      </p>
      {contracts.map((contract) => (
        <CompanyLivesCard key={contract.contractId} contract={contract} />
      ))}
    </section>
  );
}
