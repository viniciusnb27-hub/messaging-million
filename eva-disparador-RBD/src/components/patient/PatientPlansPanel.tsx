import { useEffect, useRef, useState } from "react";
import PatientPlanChangeSection from "@/components/patient/PatientPlanChangeSection";
import PatientPlanUpgradeSection from "@/components/patient/PatientPlanUpgradeSection";
import { requestPlanUpgradeFocus } from "@/lib/patient-plan-upgrade-focus";
import PatientPlanAnnualSection from "@/components/patient/PatientPlanAnnualSection";
import PatientPlanSelector from "@/components/patient/PatientPlanSelector";
import {
  isSafePatientPaymentUrl,
  type PatientPix,
  type PatientPlanCheckoutInput,
  usePatientPlanCheckout,
  usePatientPlanContext,
  usePatientPlanDependentClaim,
  usePatientPlanDependentSlotAssign,
  usePatientPlanDependentRemoveContext,
  usePatientPlanDependentSlotRemove,
  usePatientPlanIdentityConfirm,
  usePatientPlanResume,
  usePatientPlanUpgradeContext,
} from "@/lib/patient-plan-client";
import { usePatientPaymentOptions } from "@/lib/patient-payment-options";
import { PATIENT_PLAN_OPTIONS, type PatientPlanCode } from "@/lib/patient-plan-selection";
import { PatientSupportLink } from "@/components/patient/PatientFinanceSections";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import { checkDependentContact, dependentContactMessage } from "@/lib/dependent-contact";
import { formatPatientPhone, patientPhoneDigits } from "@/lib/patient-phone-format";
import { PlanPixAction } from "@/components/patient/PatientAccountPanels";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import { PATIENT_PIX_PENDING_MESSAGE } from "@/lib/mobimedical-contact";
import { businessLastCoveredDay } from "@/lib/eva/business-date";

// "YYYY-MM-DD" is a calendar day; new Date() would read it as UTC midnight and
// show the previous day in Brazil.
function calendarDay(value: string) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  return match ? `${match[3]}/${match[2]}/${match[1]}` : saoPauloDay(value);
}

// An instant (coverage ends at midnight in São Paulo) shown in the same zone:
// the device zone showed the day before in Acre or Amazonas.
function saoPauloDay(value: string) {
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime())
    ? value
    : new Intl.DateTimeFormat("pt-BR", {
        dateStyle: "short",
        timeZone: "America/Sao_Paulo",
      }).format(parsed);
}

// coverageUntil is the exclusive end (00:00 São Paulo of the next due date);
// the patient is covered until the end of the day before.
function lastCoveredDay(coverageUntil: string) {
  const day = businessLastCoveredDay(coverageUntil);
  return day ? calendarDay(day) : "";
}
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";

type AvailablePlan = {
  planCode: PatientPlanCode;
  amountCents: number;
  totalLives: number;
  dependentSlots: number;
  available: boolean;
};

type Props = {
  onClinicalRefresh: () => void;
  covered: boolean;
  /**
   * "finance" is the full plan area of the Financeiro tab. "home" keeps the
   * start page short: the CPF confirmation (it also unlocks the free visit)
   * and, at most, one call to action that opens Financeiro.
   */
  view?: "finance" | "home";
  onOpenFinance?: () => void;
  /** A seller proposal is open: it replaces self-service plan choice. */
  planChoiceBlocked?: boolean;
};

function PlanCallToAction({
  title,
  message,
  action,
  onOpenFinance,
  payUrl,
}: {
  title: string;
  message: string;
  action: string;
  onOpenFinance?: () => void;
  /** An Asaas PIX already issued: pay from the start page, one tap. */
  payUrl?: string | null;
}) {
  if (!onOpenFinance && !payUrl) return null;
  return (
    <section className="patient-notice patient-plan-cta" aria-labelledby="patient-plan-cta-title">
      <div>
        <strong id="patient-plan-cta-title">{title}</strong>
        <p>{message}</p>
      </div>
      {payUrl ? (
        <a className="patient-button" href={payUrl} target="_blank" rel="noreferrer">
          Pagar com PIX
        </a>
      ) : null}
      {onOpenFinance ? (
        <button
          type="button"
          className={payUrl ? "patient-button-secondary" : "patient-button"}
          onClick={onOpenFinance}
        >
          {action}
        </button>
      ) : null}
    </section>
  );
}

/**
 * Upgrade visível no Início (o dono não achava o upgrade, que só aparecia no
 * fim do cartão do Financeiro). Só aparece quando o banco oferece upgrade.
 */
function PlanUpgradeShortcut({
  contractId,
  onOpenFinance,
}: {
  contractId: string;
  onOpenFinance?: () => void;
}) {
  const upgrade = usePatientPlanUpgradeContext(contractId);
  const data = upgrade.data;
  if (!onOpenFinance || !data?.enabled || (!data.pending && data.options.length === 0)) return null;
  const open = () => {
    requestPlanUpgradeFocus();
    onOpenFinance();
  };
  return data.pending ? (
    <PlanCallToAction
      title="Upgrade esperando o PIX"
      message="Pague o PIX do upgrade para abrir as vagas novas do plano."
      action="Pagar o upgrade"
      onOpenFinance={open}
    />
  ) : (
    <PlanCallToAction
      title="Quer incluir mais vidas?"
      message="Faça o upgrade do plano agora e pague só a diferença dos dias que faltam."
      action="Fazer upgrade"
      onOpenFinance={open}
    />
  );
}

const PLAN_TEAM_CHECK =
  "Seu cadastro precisa de uma conferência rápida da equipe antes da contratação. Fale com a gente no WhatsApp para concluir.";
const PLAN_PAYMENT_BY_TEAM =
  "O pagamento pelo portal está indisponível agora. Fale com a equipe no WhatsApp para receber o PIX.";

// Refusals from eva_patient_plan_prepare, passed on by the checkout Edge.
const PLAN_CHECKOUT_ERRORS: Record<string, string> = {
  patient_plan_existing_coverage:
    "Você já tem cobertura ativa (plano, plano de dependente, empresa ou cortesia). Um novo plano só pode ser contratado quando ela terminar.",
  patient_plan_existing_contract_review_required:
    "Você já tem um pedido de plano em andamento. Pague ou cancele esse pedido em Meu plano antes de escolher outro.",
  patient_plan_capacity_exceeded:
    "Este plano não comporta essa quantidade de pessoas. Escolha um plano com mais vidas.",
  patient_plan_identity_required: "Confirme seu CPF no Início antes de contratar.",
  patient_plan_offer_unavailable:
    "Este plano não está disponível agora. Atualize a página para ver as opções liberadas.",
  patient_plan_invalid_selection: "Confira os CPFs e os dados da empresa e tente de novo.",
  patient_plan_customer_conflict:
    "Um dos CPFs informados já está em outro cadastro MobiMedical. Confira os números ou fale com a equipe no WhatsApp.",
  patient_terms_acceptance_required:
    "Antes de contratar, leia e aceite os Termos de Uso. Atualize a página para vê-los.",
  patient_plan_provider_unavailable:
    "O pagamento está indisponível agora. Tente de novo em alguns minutos.",
  patient_plan_checkout_unavailable:
    "O pagamento está indisponível agora. Tente de novo em alguns minutos.",
  // Two or more CRM leads with this WhatsApp number (or one already bound to
  // someone else): only the team can say which one is this patient.
  patient_plan_client_reconciliation_required: PLAN_TEAM_CHECK,
  patient_plan_dependent_conflict: PLAN_TEAM_CHECK,
  patient_plan_dependent_scope_denied: PLAN_TEAM_CHECK,
  patient_plan_terms_conflict: PLAN_TEAM_CHECK,
  patient_plan_identity_denied:
    "Não foi possível confirmar este CPF na sua conta. Confira os 11 números; se estiverem certos, fale com a equipe no WhatsApp.",
  patient_plan_checkout_gate_off: PLAN_PAYMENT_BY_TEAM,
  patient_plan_not_available: PLAN_PAYMENT_BY_TEAM,
  patient_plan_context_unavailable: PLAN_PAYMENT_BY_TEAM,
  patient_plan_idempotency_conflict:
    "Este pedido já foi enviado com outros dados. Atualize a página para ver o pedido em andamento.",
  patient_plan_resume_denied:
    "Este pagamento não pode mais ser retomado por aqui. Atualize a página; se o PIX não aparecer, fale com a equipe no WhatsApp.",
  patient_plan_access_denied: "Sua sessão expirou. Entre de novo com CPF e PIN.",
  patient_auth_required: "Sua sessão expirou. Entre de novo com CPF e PIN.",
};

// Payment-provider refusals ("patient_plan_provider_<code>"): retrying the
// same thing will not help, so they say what to do and offer the WhatsApp link.
const PROVIDER_CHECKOUT_ERRORS: Record<string, string> = {
  ambiguous_customer:
    "Encontramos mais de um cadastro de pagamento com o seu CPF. A equipe precisa conferir antes de gerar o PIX: fale com a MobiMedical no WhatsApp.",
  ambiguous_lookup:
    "Encontramos mais de um cadastro de pagamento com o seu CPF. A equipe precisa conferir antes de gerar o PIX: fale com a MobiMedical no WhatsApp.",
  customer_mismatch:
    "Os dados de pagamento do seu CPF não conferem. Fale com a MobiMedical no WhatsApp para concluir o pagamento.",
  rejected:
    "O pagamento foi recusado com os dados do seu cadastro. Confira nome e celular ou fale com a MobiMedical no WhatsApp.",
};

/** Business code from the Edge/RPC, or null for a transport failure. */
function planErrorCode(error: unknown) {
  return error instanceof Error && /^patient_[a-z0-9_]{3,80}$/.test(error.message)
    ? error.message
    : null;
}

/**
 * Message for a checkout error and whether the WhatsApp link should show. Any
 * business refusal gets the link ("tente novamente" alone loops), except a
 * payment already being prepared for the same CPF, which clears in a minute.
 */
function patientPlanCheckoutError(
  error: unknown,
  fallback: string,
): { message: string; support: boolean } {
  const code = planErrorCode(error);
  if (!code) return { message: fallback, support: false };
  if (code === "patient_plan_provider_customer_busy")
    return {
      message:
        "Já há um pagamento sendo preparado para o seu CPF. Aguarde um minuto e tente de novo.",
      support: false,
    };
  const known = PLAN_CHECKOUT_ERRORS[code];
  if (known) return { message: known, support: true };
  if (code.startsWith("patient_plan_provider_"))
    return {
      message:
        PROVIDER_CHECKOUT_ERRORS[code.slice("patient_plan_provider_".length)] ??
        "Não conseguimos gerar o PIX agora. Fale com a MobiMedical no WhatsApp para concluir o pagamento.",
      support: true,
    };
  // Receipt problems: the team issues the PIX by hand.
  if (/^patient_plan_(checkout_receipt|receipt)_/.test(code))
    return { message: PLAN_PAYMENT_BY_TEAM, support: true };
  return { message: fallback, support: true };
}

const CLAIM_REFUSED_KEY = "eva-patient-dependent-claim-refused:";

function dependentClaimRefused(userId: string) {
  try {
    return window.sessionStorage.getItem(CLAIM_REFUSED_KEY + userId) === "1";
  } catch {
    return false;
  }
}

function rememberDependentClaimRefused(userId: string) {
  try {
    window.sessionStorage.setItem(CLAIM_REFUSED_KEY + userId, "1");
  } catch {
    // Storage may be unavailable; the in-memory marker still stops retries.
  }
}

function approvedPlan(plan: AvailablePlan) {
  const known = PATIENT_PLAN_OPTIONS.find((item) => item.planCode === plan.planCode);
  return Boolean(
    known &&
    (plan.amountCents === known.amountCents || plan.amountCents === known.bandAmountCents) &&
    plan.totalLives === known.totalLives &&
    plan.dependentSlots === known.dependentSlots &&
    plan.available === true,
  );
}

function describeDependents(count: number) {
  if (count === 0) return "Nenhum dependente vinculado ainda. As vagas já estão na mensalidade.";
  if (count === 1) return "1 dependente vinculado, já incluído na mensalidade.";
  return `${count} dependentes vinculados, já incluídos na mensalidade.`;
}

// Familiar + pessoa adicional: vacancies 1 and 2 are the Familiar's own
// dependents, 3 and 4 the extra people (R$ 19,00 each, in the same charge).
const capitalize = (text: string) => text.charAt(0).toUpperCase() + text.slice(1);

function slotLabel(planCode: string | null | undefined, slotNo: number) {
  return planCode?.startsWith("FAMILY_PLUS_") && slotNo >= 3
    ? `pessoa adicional ${slotNo - 2}`
    : `dependente ${slotNo}`;
}
const slotOf = (planCode: string | null | undefined, slotNo: number) =>
  `${planCode?.startsWith("FAMILY_PLUS_") && slotNo >= 3 ? "da" : "do"} ${slotLabel(planCode, slotNo)}`;

export default function PatientPlansPanel({
  onClinicalRefresh,
  covered,
  view = "finance",
  onOpenFinance,
  planChoiceBlocked = false,
}: Props) {
  const home = view === "home";
  const context = usePatientPlanContext(true);
  const { user } = useAuth();
  const checkout = usePatientPlanCheckout();
  // Flags da empresa (cartão e tela única). Erro ou desligadas = fluxo de hoje.
  const paymentOptions = usePatientPaymentOptions(true);
  const resume = usePatientPlanResume();
  const confirmIdentity = usePatientPlanIdentityConfirm();
  const claimDependent = usePatientPlanDependentClaim();
  const assignDependentSlot = usePatientPlanDependentSlotAssign();
  const removeDependentSlot = usePatientPlanDependentSlotRemove();
  const holderFinancial = context.data?.financial;
  // Dependent swap is off until the owner turns its flag on.
  const removeContext = usePatientPlanDependentRemoveContext(
    holderFinancial?.role === "holder" && holderFinancial.status === "PAGANTE"
      ? (holderFinancial.contractId ?? null)
      : null,
  );
  const [confirmRemoval, setConfirmRemoval] = useState<number | null>(null);
  const [cpf, setCpf] = useState("");
  const [message, setMessage] = useState<string | null>(null);
  const [paymentUrl, setPaymentUrl] = useState<string | null>(null);
  const [pix, setPix] = useState<PatientPix | null>(null);
  const [cardPayment, setCardPayment] = useState(false);
  const [locked, setLocked] = useState(false);
  const [pixPending, setPixPending] = useState(false);
  // A refusal only the team can solve: show the WhatsApp link with the message.
  const [needsSupport, setNeedsSupport] = useState(false);
  const [slotCpfs, setSlotCpfs] = useState<Record<number, string>>({});
  const [slotPhones, setSlotPhones] = useState<Record<number, string>>({});
  const claimedForUser = useRef<string | null>(null);
  const userKey = user?.id ?? null;
  const actorRef = useRef(userKey);
  actorRef.current = userKey;
  useEffect(() => {
    setCpf("");
    setMessage(null);
    setPaymentUrl(null);
    setPix(null);
    setLocked(false);
    setNeedsSupport(false);
    setSlotCpfs({});
    setSlotPhones({});
    setConfirmRemoval(null);
    claimedForUser.current = null;
  }, [userKey]);
  // The dependent-slot claim is a best-effort background check. Some accounts
  // (separate patient principals) are refused by design; remember that for
  // this browser session so it is not retried on every mount or unlock.
  const claim = async () => {
    if (claimedForUser.current === userKey || claimDependent.isPending || !userKey) return;
    if (dependentClaimRefused(userKey)) return;
    claimedForUser.current = userKey;
    try {
      const result = await claimDependent.mutateAsync();
      if (actorRef.current === userKey && result.claimed) onClinicalRefresh();
    } catch (error) {
      // A refusal carries its business code ("patient_plan_dependent_scope_denied")
      // or operation_denied; only a transport failure is worth retrying.
      if (
        error instanceof Error &&
        (error.message === "operation_denied" || /_(denied|conflict)$/.test(error.message))
      )
        rememberDependentClaimRefused(userKey);
      else if (actorRef.current === userKey) claimedForUser.current = null;
    }
  };
  useEffect(() => {
    if (context.data && context.data.identityRequired !== true && !context.data.dependent)
      void claim();
    // Claim is intentionally once per mounted portal context.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [context.data?.identityRequired, context.data?.dependent, userKey]);

  if (context.isLoading)
    return home ? null : <p className="patient-notice">Conferindo planos disponíveis…</p>;
  if (context.error)
    return home ? null : (
      <div className="patient-notice patient-notice-error patient-notice-stack" role="alert">
        <p>Não foi possível conferir os planos. Confira a internet e tente de novo.</p>
        <button
          type="button"
          className="patient-button-secondary"
          disabled={context.isFetching}
          onClick={() => void context.refetch()}
        >
          {context.isFetching ? "Conferindo…" : "Tentar novamente"}
        </button>
        <PatientSupportLink />
      </div>
    );
  const data = context.data;
  if (!data) return null;
  const financial = data.financial;
  if (home && data.dependent) return null;
  if (home && financial && financial.status !== "PENDENTE") {
    if (financial.status === "PAGANTE")
      return financial.role === "holder" &&
        financial.contractId &&
        !financial.postpaid &&
        financial.courtesy?.status !== "ATIVA" &&
        financial.trial?.status !== "ATIVA" ? (
        <PlanUpgradeShortcut contractId={financial.contractId} onOpenFinance={onOpenFinance} />
      ) : null;
    if (financial.postpaid)
      return (
        <section className="patient-notice" role="status">
          <strong>
            {financial.status === "ATRASADO"
              ? "Pronto atendimento pausado"
              : "Seu acesso pela empresa terminou"}
          </strong>
          <p>
            {financial.status === "ATRASADO"
              ? "A empresa que paga o seu plano tem uma fatura em aberto. Fale com o responsável da empresa; você não precisa pagar nada."
              : "Seu CPF não está mais na lista de vidas da empresa. Fale com o responsável da empresa."}
          </p>
        </section>
      );
    return financial.status === "ATRASADO" ? (
      <PlanCallToAction
        title="Pagamento do plano em atraso"
        message="Pague a mensalidade em aberto para voltar a usar o pronto atendimento."
        action="Abrir Financeiro"
        onOpenFinance={onOpenFinance}
        payUrl={
          financial.paymentUrl && isSafePatientPaymentUrl(financial.paymentUrl)
            ? financial.paymentUrl
            : null
        }
      />
    ) : financial.trial ? (
      <PlanCallToAction
        title="Sua degustação terminou"
        message="Escolha um plano para continuar usando o pronto atendimento."
        action="Ver planos"
        onOpenFinance={onOpenFinance}
      />
    ) : financial.courtesy ? (
      <PlanCallToAction
        title="Sua cortesia terminou"
        message="Escolha um plano para continuar usando o pronto atendimento."
        action="Ver planos"
        onOpenFinance={onOpenFinance}
      />
    ) : (
      <PlanCallToAction
        title="Seu plano foi cancelado"
        message="Consulte as opções de plano para voltar a usar o pronto atendimento."
        action="Ver planos"
        onOpenFinance={onOpenFinance}
      />
    );
  }
  // A cancelled plan whose paid month is over may be contracted again here
  // (the database refuses only while the old coverage lasts).
  const recontract =
    financial?.status === "CANCELADO" &&
    !financial.postpaid &&
    !financial.canConsultPaid &&
    !data.dependent &&
    data.contracts.length === 0;
  // An ended 30-day courtesy (20261024270200) goes back to the normal purchase:
  // the plan list, or the resume of a plan already chosen and not yet paid.
  const courtesyEnded =
    financial?.status === "CANCELADO" &&
    financial.courtesy != null &&
    !financial.contractId &&
    !financial.postpaid &&
    !financial.canConsultPaid &&
    !data.dependent;
  const courtesyActive = financial?.status === "PAGANTE" && financial.courtesy?.status === "ATIVA";
  // Degustação (20261026210000): same shape as the courtesy, no charge.
  const trialEnded =
    financial?.status === "CANCELADO" &&
    financial.trial != null &&
    !financial.contractId &&
    !financial.postpaid &&
    !financial.canConsultPaid &&
    !data.dependent;
  const trialActive = financial?.status === "PAGANTE" && financial.trial?.status === "ATIVA";
  // C-Level courtesy (20261029460000): no end date, so no coverage date and no purchase.
  const permanentCourtesy = financial?.status === "PAGANTE" && financial.permanentCourtesy === true;
  if (
    financial &&
    financial.status !== "PENDENTE" &&
    !recontract &&
    !courtesyEnded &&
    !trialEnded
  ) {
    const labels = {
      PAGANTE: "Plano ativo",
      ATRASADO: "Pagamento em atraso",
      CANCELADO: "Plano cancelado",
    } as const;
    const amount =
      typeof financial.amountCents === "number"
        ? new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(
            financial.amountCents / 100,
          )
        : null;
    const safePaymentUrl =
      !data.dependent && financial.paymentUrl && isSafePatientPaymentUrl(financial.paymentUrl)
        ? financial.paymentUrl
        : null;
    // Every dependent the plan pays for, 1..capacity: a CPF left blank at
    // checkout (or a plan accepted from a proposal) has no slot row yet.
    const detail = financial.dependentSlotsDetail ?? [];
    const capacity = Math.max(
      financial.dependentCapacity ?? 0,
      ...detail.map((slot) => slot.slotNo),
    );
    const openSlots =
      financial.role === "holder" &&
      financial.contractId &&
      !financial.postpaid &&
      financial.status !== "CANCELADO"
        ? Array.from({ length: capacity }, (_, index) => index + 1)
            .filter((slotNo) => !detail.some((slot) => slot.slotNo === slotNo && slot.claimed))
            .map((slotNo) => ({
              slotNo,
              reserved: detail.some((slot) => slot.slotNo === slotNo),
            }))
        : [];
    const claimedCount = detail.filter((slot) => slot.claimed).length;
    // Swapping a dependent: only on a paid plan; the database counts the swaps.
    const claimedSlots =
      removeContext.data?.enabled === true &&
      financial.role === "holder" &&
      financial.contractId &&
      !financial.postpaid &&
      financial.status === "PAGANTE"
        ? detail.filter((slot) => slot.claimed).map((slot) => slot.slotNo)
        : [];
    const removeSlot = async (slotNo: number) => {
      if (!financial.contractId || removeDependentSlot.isPending) return;
      try {
        setMessage(null);
        await removeDependentSlot.mutateAsync({ contractId: financial.contractId, slotNo });
        setConfirmRemoval(null);
        setMessage(
          "Dependente removido do plano. O acesso dele ao pronto atendimento terminou agora. A vaga está livre para outro CPF.",
        );
      } catch (error) {
        const code = error instanceof Error ? error.message : "";
        setConfirmRemoval(null);
        setMessage(
          code === "patient_plan_dependent_swap_limit"
            ? "Este plano já usou as 2 trocas de dependente dos últimos 12 meses. Fale com a equipe MobiMedical."
            : code === "patient_plan_slot_payment_required"
              ? "A troca de dependente só pode ser feita com o plano pago e em dia."
              : code === "patient_plan_slot_not_found"
                ? "Esta vaga já está livre. Atualize a página."
                : code === "patient_plan_dependent_remove_disabled"
                  ? "A troca de dependente não está liberada agora. Fale com a equipe MobiMedical."
                  : "Não foi possível remover agora. Tente de novo em alguns minutos.",
        );
      }
    };
    const assignSlot = async (slotNo: number) => {
      if (!financial.contractId || assignDependentSlot.isPending) return;
      const cpfValue = slotCpfs[slotNo] ?? "";
      const phoneValue = slotPhones[slotNo] ?? "";
      // Dependente exige CPF válido e celular: avisa antes de enviar.
      const contact = checkDependentContact(cpfValue, phoneValue);
      if (!contact.ok) {
        setMessage(contact.message);
        return;
      }
      try {
        setMessage(null);
        await assignDependentSlot.mutateAsync({
          contractId: financial.contractId,
          slotNo,
          cpf: cpfValue,
          phone: phoneValue,
        });
        setSlotCpfs((current) => ({ ...current, [slotNo]: "" }));
        setSlotPhones((current) => ({ ...current, [slotNo]: "" }));
        setMessage(
          "CPF reservado no plano, já incluído na mensalidade. Para usar, a pessoa entra no portal com o próprio CPF e celular (Quero ser cliente).",
        );
      } catch (error) {
        const code = error instanceof Error ? error.message : "";
        setMessage(
          dependentContactMessage(code) ??
            (code === "patient_plan_slot_payment_required"
              ? "Os dependentes entram depois que o pagamento do plano for confirmado. Atualize a página depois de pagar."
              : code === "patient_plan_slot_identity_conflict"
                ? "Este CPF já está em outro plano MobiMedical. Confira o número ou fale com a equipe."
                : code === "patient_plan_slot_capacity_or_identity_invalid"
                  ? "Use o CPF do dependente, não o seu. O titular já está coberto pelo plano."
                  : code === "patient_plan_slot_already_claimed"
                    ? "Esta vaga já foi usada por um dependente que entrou no portal. Atualize a página."
                    : code === "patient_plan_slot_invalid" || code === "invalid_cpf"
                      ? "Confira o CPF: ele precisa ter 11 números válidos."
                      : code === "patient_auth_unavailable"
                        ? "O sistema está instável agora. Tente de novo em alguns minutos."
                        : "Não foi possível salvar este CPF agora. Confira os dados e tente novamente."),
        );
      }
    };
    return (
      <section
        className="patient-card patient-plan-summary"
        data-status={financial.status}
        aria-labelledby="patient-financial-status-title"
      >
        <h2 id="patient-financial-status-title">{labels[financial.status]}</h2>
        {financial.planLabel ? <p className="patient-plan-label">{financial.planLabel}</p> : null}
        {amount ? <p className="patient-plan-price">{amount} por mês</p> : null}
        {financial.coverageUntil && !courtesyActive && !trialActive && !permanentCourtesy ? (
          <p className="patient-plan-fact">
            Coberto até {lastCoveredDay(financial.coverageUntil)}, às 23:59
          </p>
        ) : null}
        {financial.postpaid ? (
          <p className="patient-plan-fact">
            Plano pago pela empresa. Você não recebe cobrança; dúvidas sobre o seu acesso, fale com
            o responsável da empresa.
          </p>
        ) : null}
        {financial.nextDueDate && !financial.postpaid ? (
          <p className="patient-plan-fact">
            Próximo vencimento: {calendarDay(financial.nextDueDate)}
          </p>
        ) : null}
        {capacity > 0 && !financial.postpaid ? (
          <p className="patient-plan-fact">
            {describeDependents(claimedCount)} O plano tem{" "}
            {financial.planCode?.startsWith("FAMILY_PLUS_") && capacity > 2
              ? `2 vagas de dependente e ${capacity - 2} de pessoa adicional`
              : capacity === 1
                ? "1 vaga de dependente"
                : `${capacity} vagas de dependente`}
            .
          </p>
        ) : null}
        {financial.status === "ATRASADO" && safePaymentUrl ? (
          <a className="patient-button" href={safePaymentUrl} target="_blank" rel="noreferrer">
            Pagar com PIX
          </a>
        ) : null}
        {financial.postpaid ? null : financial.status === "CANCELADO" ? (
          <p>
            {financial.coverageUntil
              ? `Você poderá contratar um novo plano aqui depois de ${lastCoveredDay(financial.coverageUntil)}, último dia do acesso atual.`
              : "Você poderá contratar um novo plano aqui quando o acesso atual terminar."}
          </p>
        ) : financial.status === "ATRASADO" && !safePaymentUrl && !data.dependent ? (
          // The plan's own unissued PIX (e.g. a failed first attempt) is resumed
          // right here; only without a single matching contract the team is asked.
          data.pendingContracts?.length === 1 &&
          data.pendingContracts[0].contractId === financial.contractId ? (
            <>
              <p>Gere o PIX desta mensalidade e pague pelo app do seu banco.</p>
              <PlanPixAction
                contractId={financial.contractId}
                amount={amount}
                dueLabel={
                  financial.nextDueDate ? `Vencimento ${calendarDay(financial.nextDueDate)}` : null
                }
              />
            </>
          ) : (
            <>
              <p>
                O PIX desta mensalidade ainda não está disponível aqui. Chame a equipe para pagar.
              </p>
              <PatientSupportLink />
            </>
          )
        ) : !data.dependent ? (
          financial.status === "PAGANTE" && financial.role === "holder" && financial.contractId ? (
            <>
              <PatientPlanUpgradeSection contractId={financial.contractId} />
              <PatientPlanAnnualSection contractId={financial.contractId} />
              <PatientPlanChangeSection contractId={financial.contractId} />
            </>
          ) : trialActive ? (
            <p className="patient-muted">
              Degustação sem cobrança.{" "}
              {financial.trial?.kind === "CONSULTA"
                ? "Depois da consulta grátis, você poderá contratar um plano aqui."
                : "Depois dela, você poderá contratar um plano aqui."}
            </p>
          ) : courtesyActive ? (
            <p className="patient-muted">
              Cortesia sem cobrança: use o pronto atendimento à vontade até o fim dela. Depois, você
              poderá contratar um plano aqui.
            </p>
          ) : permanentCourtesy ? (
            <p className="patient-muted">
              Cortesia sem cobrança: use o pronto atendimento à vontade.
            </p>
          ) : (
            <p className="patient-muted">
              Para mudar de plano ou incluir mais vidas, fale com a equipe MobiMedical.
            </p>
          )
        ) : null}
        {claimedSlots.length > 0 ? (
          <div aria-label="Dependentes que já usam o plano">
            <h3>Trocar dependente</h3>
            <p>
              Você pode remover um dependente e colocar outro CPF na vaga. São até 2 trocas a cada
              12 meses
              {typeof removeContext.data?.swapsLeft === "number"
                ? ` (restam ${removeContext.data.swapsLeft})`
                : ""}
              . Quem sai perde o acesso ao pronto atendimento na hora.
            </p>
            {claimedSlots.map((slotNo) => (
              <div key={slotNo} className="patient-plan-field">
                <span>{capitalize(slotLabel(financial.planCode, slotNo))}: já usa o plano</span>
                {confirmRemoval === slotNo ? (
                  <>
                    <button
                      type="button"
                      className="patient-button"
                      disabled={removeDependentSlot.isPending}
                      onClick={() => void removeSlot(slotNo)}
                    >
                      {removeDependentSlot.isPending
                        ? "Removendo…"
                        : `Confirmar remoção ${slotOf(financial.planCode, slotNo)}`}
                    </button>
                    <button
                      type="button"
                      className="patient-button-secondary"
                      disabled={removeDependentSlot.isPending}
                      onClick={() => setConfirmRemoval(null)}
                      autoFocus
                    >
                      Manter dependente
                    </button>
                  </>
                ) : (
                  <button
                    type="button"
                    className="patient-button-secondary"
                    disabled={removeDependentSlot.isPending}
                    onClick={() => setConfirmRemoval(slotNo)}
                  >
                    {`Remover ${slotLabel(financial.planCode, slotNo)}`}
                  </button>
                )}
              </div>
            ))}
            {message && openSlots.length === 0 ? <p role="status">{message}</p> : null}
          </div>
        ) : null}
        {openSlots.length > 0 ? (
          <div aria-label="Dependentes do plano">
            <h3>Adicionar dependente</h3>
            <p>
              Informe o CPF e o celular de cada pessoa. As vagas já estão na mensalidade. Se for
              menor sem celular, use o seu. Depois, cada pessoa entra no portal com o próprio CPF e
              celular.
            </p>
            {openSlots.map((slot) => {
              const value = slotCpfs[slot.slotNo] ?? "";
              const phoneValue = slotPhones[slot.slotNo] ?? "";
              return (
                <div key={slot.slotNo} className="patient-plan-field">
                  <label htmlFor={`patient-dependent-cpf-${slot.slotNo}`}>
                    {slot.reserved
                      ? `${capitalize(slotLabel(financial.planCode, slot.slotNo))}: CPF já informado, aguardando o cadastro. Para trocar, digite outro CPF`
                      : `CPF ${slotOf(financial.planCode, slot.slotNo)}`}
                  </label>
                  <input
                    id={`patient-dependent-cpf-${slot.slotNo}`}
                    inputMode="numeric"
                    autoComplete="off"
                    placeholder="000.000.000-00"
                    required
                    aria-required
                    value={formatCpf(value)}
                    onChange={(event) =>
                      setSlotCpfs((current) => ({
                        ...current,
                        [slot.slotNo]: cpfDigits(event.target.value),
                      }))
                    }
                  />
                  <label htmlFor={`patient-dependent-phone-${slot.slotNo}`}>
                    {`Celular ${slotOf(financial.planCode, slot.slotNo)}`}
                  </label>
                  <input
                    id={`patient-dependent-phone-${slot.slotNo}`}
                    type="tel"
                    inputMode="tel"
                    autoComplete="off"
                    placeholder="(00) 90000-0000"
                    required
                    aria-required
                    value={formatPatientPhone(phoneValue)}
                    onChange={(event) =>
                      setSlotPhones((current) => ({
                        ...current,
                        [slot.slotNo]: patientPhoneDigits(event.target.value),
                      }))
                    }
                  />
                  <button
                    type="button"
                    className="patient-button"
                    disabled={
                      assignDependentSlot.isPending || !checkDependentContact(value, phoneValue).ok
                    }
                    onClick={() => void assignSlot(slot.slotNo)}
                  >
                    {assignDependentSlot.isPending
                      ? "Salvando…"
                      : `Salvar ${slotLabel(financial.planCode, slot.slotNo)}`}
                  </button>
                </div>
              );
            })}
            {message ? <p role="status">{message}</p> : null}
          </div>
        ) : null}
      </section>
    );
  }
  if (covered || data.dependent) return null;
  if (data.identityRequired === true) {
    const confirm = async () => {
      try {
        setMessage(null);
        await confirmIdentity.mutateAsync(cpf.replace(/\D/g, "").slice(0, 11));
        if (actorRef.current !== userKey) return;
        await context.refetch();
        if (actorRef.current !== userKey) return;
        onClinicalRefresh();
        setMessage("Identidade confirmada. Você já pode consultar os planos disponíveis.");
      } catch (error) {
        if (actorRef.current !== userKey) return;
        const refusal = patientPlanCheckoutError(
          error,
          "Não foi possível confirmar seu CPF agora. Tente novamente.",
        );
        setNeedsSupport(refusal.support);
        setMessage(refusal.message);
      }
    };
    return (
      <section className="patient-notice" aria-labelledby="patient-plan-identity-title">
        <h2 id="patient-plan-identity-title">Confirme seu CPF</h2>
        <div className="patient-plan-field">
          <label htmlFor="patient-plan-identity-cpf">CPF do paciente</label>
          <input
            id="patient-plan-identity-cpf"
            inputMode="numeric"
            autoComplete="off"
            maxLength={11}
            value={cpf}
            onChange={(event) => setCpf(event.target.value.replace(/\D/g, "").slice(0, 11))}
          />
        </div>
        <button
          type="button"
          className="patient-button"
          disabled={confirmIdentity.isPending || cpf.length !== 11}
          onClick={() => void confirm()}
        >
          {confirmIdentity.isPending ? "Confirmando…" : "Confirmar CPF"}
        </button>
        {message ? <p role="alert">{message}</p> : null}
        {needsSupport ? <PatientSupportLink /> : null}
      </section>
    );
  }
  // A plan waiting for its first PIX is paid from the start page itself:
  // the same idempotent resume as in Financeiro, never a new charge.
  if (home && data.contracts.length === 0)
    return data.plans.some(approvedPlan) ? (
      <PlanCallToAction
        title="Planos MobiMedical"
        message="Pronto atendimento por vídeo para você e sua família. Veja os planos no Financeiro."
        action="Ver planos"
        onOpenFinance={onOpenFinance}
      />
    ) : null;
  if (data.contracts.length > 0) {
    const resumePayment = async () => {
      try {
        setMessage(null);
        const result = await resume.mutateAsync(data.contracts[0].contractId);
        if (actorRef.current !== userKey) return;
        if (result.status === "CREATED" && isSafePatientPaymentUrl(result.paymentUrl)) {
          setPaymentUrl(result.paymentUrl);
          setPix(result.pix ?? null);
          setMessage("Use o pagamento já preparado. Nenhuma cobrança adicional foi criada.");
        } else if (result.status === "UNKNOWN" || result.status === "IN_PROGRESS") {
          setLocked(true);
          setMessage(
            "Seu pagamento está em verificação. Atualize esta página em alguns minutos; se continuar assim, fale com a equipe no WhatsApp.",
          );
        } else {
          setPixPending(true);
          setMessage(PATIENT_PIX_PENDING_MESSAGE);
        }
      } catch (error) {
        if (actorRef.current !== userKey) return;
        const refusal = patientPlanCheckoutError(
          error,
          "Não foi possível retomar o pagamento agora. Atualize o portal para conferir seu plano.",
        );
        setNeedsSupport(refusal.support);
        setMessage(refusal.message);
      }
    };
    return (
      <section className="patient-card">
        <h2>{home ? "Pagamento do plano pendente" : "Minha contratação"}</h2>
        <p>
          Seu plano já está registrado. A cobertura será liberada após a confirmação do pagamento.
        </p>
        {!paymentUrl ? (
          <button
            type="button"
            className="patient-button"
            disabled={locked || resume.isPending}
            onClick={() => void resumePayment()}
          >
            {resume.isPending ? "Buscando o PIX…" : "Ver o PIX para pagar"}
          </button>
        ) : (
          <PatientPixPayment pix={pix} paymentUrl={paymentUrl} />
        )}
        {message ? <p role="status">{message}</p> : null}
        {pixPending || locked || needsSupport ? <PatientSupportLink /> : null}
      </section>
    );
  }
  if (planChoiceBlocked)
    return (
      <p className="patient-notice">
        Você recebeu uma proposta do consultor. Confira em Propostas para você, acima.
      </p>
    );
  const plans = data.plans.filter(approvedPlan);
  if (plans.length === 0)
    return (
      <section className="patient-card" aria-labelledby="patient-plan-unavailable-title">
        <h2 id="patient-plan-unavailable-title">Contratação pelo portal ainda não liberada</h2>
        <p>
          Os planos ainda não estão liberados para contratar por aqui. Para contratar agora, fale
          com a equipe MobiMedical no WhatsApp: ela confirma o plano e envia o PIX.
        </p>
        <PatientSupportLink />
      </section>
    );
  const submit = async (selection: PatientPlanCheckoutInput) => {
    if (locked) return;
    setMessage(null);
    setNeedsSupport(false);
    setPaymentUrl(null);
    setPix(null);
    setCardPayment(false);
    try {
      const result = await checkout.mutateAsync(selection);
      if (actorRef.current !== userKey) return;
      if (result.status === "UNKNOWN" || result.status === "IN_PROGRESS") {
        setLocked(true);
        setMessage(
          "Sua solicitação está em verificação. Atualize esta página em alguns minutos antes de tentar de novo; se continuar assim, fale com a equipe no WhatsApp.",
        );
        return;
      }
      if (result.status === "DRAFT_PREPARED") {
        setPixPending(true);
        setMessage(PATIENT_PIX_PENDING_MESSAGE);
        return;
      }
      if (result.status === "CREATED" && isSafePatientPaymentUrl(result.paymentUrl)) {
        setPaymentUrl(result.paymentUrl);
        setPix(result.pix ?? null);
        const card =
          result.billingType === "CREDIT_CARD" ||
          (selection.paymentMethod === "CREDIT_CARD" && !result.pix);
        setCardPayment(card);
        setMessage(
          card
            ? "Sua cobrança foi preparada. Abra o link e informe o cartão na página segura do Asaas; as próximas mensalidades serão cobradas no mesmo cartão."
            : "Sua cobrança foi preparada. Abra o link para pagar com PIX.",
        );
      } else
        setMessage(
          "Seu pedido foi registrado, mas o PIX não ficou pronto. Atualize a página em alguns minutos; se o PIX não aparecer, fale com a equipe no WhatsApp.",
        );
    } catch (error) {
      if (actorRef.current !== userKey) return;
      const refusal = patientPlanCheckoutError(
        error,
        "Não foi possível preparar o plano agora. Tente de novo em alguns minutos; se continuar, fale com a MobiMedical no WhatsApp.",
      );
      setNeedsSupport(refusal.support);
      setMessage(refusal.message);
    }
  };
  return (
    <section className="patient-card" aria-labelledby="patient-plan-title">
      {trialEnded ? (
        <p className="patient-notice" role="status">
          Sua degustação terminou. Escolha um plano abaixo para continuar usando o pronto
          atendimento.
        </p>
      ) : courtesyEnded ? (
        <p className="patient-notice" role="status">
          Sua cortesia terminou. Escolha um plano abaixo para continuar usando o pronto atendimento.
        </p>
      ) : recontract ? (
        <p className="patient-notice" role="status">
          Seu plano anterior foi cancelado. Escolha um novo plano abaixo para voltar a usar o pronto
          atendimento.
        </p>
      ) : null}
      <PatientPlanSelector
        onSubmit={submit}
        disabled={locked}
        submitting={checkout.isPending}
        availablePlans={plans.map((plan) => plan.planCode)}
        catalog={plans}
        cardEnabled={paymentOptions.cardEnabled}
        singleScreen={paymentOptions.singleScreen}
      />
      {message ? (
        <p className="patient-notice" role="status">
          {message}
        </p>
      ) : null}
      {paymentUrl ? (
        <PatientPixPayment pix={pix} paymentUrl={paymentUrl} card={cardPayment} />
      ) : null}
      {pixPending || locked || needsSupport ? <PatientSupportLink /> : null}
    </section>
  );
}
