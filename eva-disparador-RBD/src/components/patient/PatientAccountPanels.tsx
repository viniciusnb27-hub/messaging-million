import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  CreditCard,
  FileText,
  KeyRound,
  Lock,
  LogOut,
  Mail,
  Moon,
  Phone,
  ShieldCheck,
  Sun,
} from "lucide-react";
import { isPatientBffEnabled, patientAuthRequest } from "@/lib/patient-auth-client";
import { PatientPhoneChangeCard } from "@/components/patient/PatientPhoneChangeCard";
import { Link } from "react-router-dom";
import { PATIENT_PRIVACY_POLICY_PATH } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE_PATH } from "@/lib/patient-terms-of-use";
import { usePatientAuth } from "@/hooks/usePatientAuth";
import { MOBIMEDICAL_PLAN_SUPPORT_URL } from "@/lib/mobimedical-contact";
import { PatientPixPayment } from "@/components/patient/PatientPixPayment";
import {
  isSafePatientPaymentUrl,
  usePatientPlanResume,
  type PatientPlanCheckoutResult,
  type PatientPlanPendingContract,
} from "@/lib/patient-plan-client";
import {
  isSafePaymentUrl,
  useClientPaymentPortal,
  type ClientPaymentSnapshot,
} from "@/lib/eva/clinic-client";
import {
  PatientAccountSettingsError,
  readPatientContactEmail,
  updatePatientContactEmail,
  updatePatientPassword,
  requestPatientAccountDeletion,
  type PatientAccountDeletion,
} from "@/lib/patient-account-settings";

type PatientPaymentsPanelProps = {
  payments: ReturnType<typeof useClientPaymentPortal>;
  /** Holder plan contracts without a PIX (usePatientPlanContext). */
  pendingPlanContracts?: PatientPlanPendingContract[];
};

type PatientProfilePanelProps = {
  user:
    | {
        id: string;
        phone?: string;
        email?: string;
        user_metadata?: Record<string, unknown>;
      }
    | null
    | undefined;
  dark: boolean;
  onThemeChange: (dark: boolean) => void;
  onSignOut: () => void;
  accountError: string | null;
};

// Channel named in section 11 of the Privacy Policy (Encarregado).
const PATIENT_PRIVACY_CONTACT_EMAIL = "juridico@mobimedical.com.br";

function formatCurrency(amountCents: number) {
  return new Intl.NumberFormat("pt-BR", {
    style: "currency",
    currency: "BRL",
  }).format(amountCents / 100);
}

function formatDate(value: string) {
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

function isSafePatientEmail(value: string | undefined): value is string {
  if (!value) return false;
  const email = value.trim();
  return (
    /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) &&
    !/@(?:cpf|internal)\./i.test(email) &&
    !/\.(?:invalid|local)$/i.test(email) &&
    !/^(?:cpf|internal|unknown)[+._-]?/i.test(email)
  );
}

function isSafePatientPhone(value: string | undefined): value is string {
  if (!value) return false;
  const phone = value.trim();
  const digits = phone.replace(/\D/g, "");
  return digits.length >= 10 && digits.length <= 13 && !/^(\d)\1+$/.test(digits);
}

function PixSupportFallback() {
  return (
    <span className="patient-muted text-sm">
      PIX desta parcela ainda não gerado.{" "}
      <a
        className="underline"
        href={MOBIMEDICAL_PLAN_SUPPORT_URL}
        target="_blank"
        rel="noopener noreferrer"
      >
        Pedir o PIX à equipe no WhatsApp
      </a>
    </span>
  );
}

/**
 * The first installment of the holder's own plan contract that never got a
 * PIX: same amount and due date as exactly one pending contract. Anything
 * else (or an ambiguous match) keeps the WhatsApp fallback. The resume itself
 * rechecks ownership in the database.
 */
export function matchPendingPlanContract(
  item: ClientPaymentSnapshot["open"][number],
  contracts: PatientPlanPendingContract[] | undefined,
): string | null {
  if (item.installmentNumber !== 1 || isSafePaymentUrl(item.paymentUrl) || !contracts?.length)
    return null;
  const matches = contracts.filter(
    (contract) => contract.dueDate === item.dueDate && contract.amountCents === item.amountCents,
  );
  return matches.length === 1 ? matches[0].contractId : null;
}

/** "Gerar PIX": the contract's idempotent resume; it never creates a second charge. */
export function PlanPixAction({
  contractId,
  amount,
  dueLabel,
}: {
  contractId: string | null;
  amount?: string | null;
  dueLabel?: string | null;
}) {
  if (!contractId) return <PixSupportFallback />;
  return <PlanPixResume contractId={contractId} amount={amount} dueLabel={dueLabel} />;
}

function PlanPixResume({
  contractId,
  amount,
  dueLabel,
}: {
  contractId: string;
  amount?: string | null;
  dueLabel?: string | null;
}) {
  const resume = usePatientPlanResume();
  const [result, setResult] = useState<PatientPlanCheckoutResult | null>(null);
  const [failed, setFailed] = useState(false);
  const generate = async () => {
    setFailed(false);
    try {
      setResult(await resume.mutateAsync(contractId));
    } catch {
      setFailed(true);
    }
  };
  if (result?.status === "CREATED" && (result.pix || isSafePatientPaymentUrl(result.paymentUrl)))
    return (
      <PatientPixPayment
        pix={result.pix}
        paymentUrl={result.paymentUrl}
        amount={amount}
        dueLabel={dueLabel}
      />
    );
  if (result?.status === "UNKNOWN" || result?.status === "IN_PROGRESS")
    return (
      <p role="status" className="patient-muted text-sm">
        Seu PIX está em verificação. Atualize os pagamentos em alguns minutos.
      </p>
    );
  if (failed || result) return <PixSupportFallback />;
  return (
    <button
      type="button"
      className="patient-button"
      disabled={resume.isPending}
      onClick={() => void generate()}
    >
      {resume.isPending ? "Gerando o PIX…" : "Gerar PIX"}
    </button>
  );
}

export function PatientPaymentsPanel({
  payments,
  pendingPlanContracts,
}: PatientPaymentsPanelProps) {
  const snapshot = payments.error ? undefined : payments.data;
  const open = [...(snapshot?.open ?? [])].sort((a, b) => a.dueDate.localeCompare(b.dueDate));
  const nextPayment = open[0];
  const paidMonths = new Map<string, ClientPaymentSnapshot["paid"]>();
  for (const item of [...(snapshot?.paid ?? [])].sort(
    (a, b) => Date.parse(b.paidAt) - Date.parse(a.paidAt),
  )) {
    const dateOnly = /^(\d{4})-(\d{2})-(\d{2})$/.exec(item.paidAt);
    const parsed = dateOnly ? new Date(`${item.paidAt}T12:00:00-03:00`) : new Date(item.paidAt);
    const month = Number.isNaN(parsed.getTime())
      ? "Data não informada"
      : new Intl.DateTimeFormat("pt-BR", {
          month: "long",
          year: "numeric",
          timeZone: "America/Sao_Paulo",
        }).format(parsed);
    const items = paidMonths.get(month) ?? [];
    items.push(item);
    paidMonths.set(month, items);
  }

  return (
    <section className="patient-card patient-payments" aria-labelledby="patient-payments-title">
      <div className="patient-payments-head">
        <span className="patient-icon" aria-hidden="true">
          <CreditCard className="size-5" />
        </span>
        <div className="patient-payments-intro">
          <p className="patient-eyebrow">Financeiro</p>
          <h2 id="patient-payments-title">Meus pagamentos</h2>
          <p className="patient-muted">
            Consulte vencimentos, pague cobranças disponíveis e acompanhe o extrato do seu plano.
          </p>
        </div>
        <button
          className="patient-button-secondary patient-payments-refresh"
          type="button"
          disabled={payments.isFetching}
          onClick={() => void payments.refetch()}
        >
          {payments.isFetching ? "Atualizando pagamentos…" : "Atualizar pagamentos"}
        </button>
      </div>

      {payments.isLoading ? (
        <p role="status" className="patient-muted text-sm">
          Carregando seus pagamentos…
        </p>
      ) : null}

      {payments.error ? (
        <div className="patient-payments-error" role="alert">
          <p className="text-sm text-destructive">Não foi possível carregar seus pagamentos.</p>
          <button
            className="patient-button-secondary"
            type="button"
            onClick={() => payments.refetch()}
          >
            Tentar novamente
          </button>
        </div>
      ) : null}

      {snapshot ? (
        <div
          className="patient-next-payment"
          aria-label="Próximo pagamento"
          data-overdue={nextPayment?.status === "overdue" ? "true" : undefined}
        >
          <h3>Próximo pagamento</h3>
          {nextPayment ? (
            <div className="patient-next-payment-main">
              <p className="patient-next-payment-amount">
                {formatCurrency(nextPayment.amountCents)}
              </p>
              <p className="patient-next-payment-when">
                {nextPayment.status === "overdue" ? "Vencido em" : "Vencimento em"}{" "}
                {formatDate(nextPayment.dueDate)} · parcela {nextPayment.installmentNumber}
              </p>
            </div>
          ) : (
            <p className="patient-muted">
              Nenhuma parcela em aberto. O próximo vencimento aparece aqui assim que for registrado.
            </p>
          )}
          <p className="patient-muted patient-payments-hint">
            Após pagar, atualize para conferir a confirmação. Abrir o Pix não confirma o pagamento.
          </p>
        </div>
      ) : null}

      {snapshot?.open.length ? (
        <div className="patient-payments-block">
          <h3>Em aberto</h3>
          <ul className="patient-pay-list">
            {open.map((item, index) => (
              <li
                key={`open-${item.installmentNumber}-${item.dueDate}-${index}`}
                className="patient-pay-row"
              >
                <div className="patient-pay-row-main">
                  <strong>Parcela {item.installmentNumber}</strong>
                  <small>vencimento {formatDate(item.dueDate)}</small>
                </div>
                <span className="patient-pay-amount">{formatCurrency(item.amountCents)}</span>
                <span
                  className="patient-chip"
                  data-tone={item.status === "overdue" ? "danger" : "warning"}
                >
                  {item.status === "overdue" ? "Em atraso" : "Aguardando pagamento"}
                </span>
                <div className="patient-pay-row-action">
                  {isSafePaymentUrl(item.paymentUrl) ? (
                    <a
                      className="patient-button"
                      target="_blank"
                      rel="noopener noreferrer"
                      href={item.paymentUrl}
                      aria-label={`Pagar parcela ${item.installmentNumber} com PIX`}
                    >
                      Pagar com PIX
                    </a>
                  ) : (
                    <PlanPixAction
                      contractId={matchPendingPlanContract(item, pendingPlanContracts)}
                      amount={formatCurrency(item.amountCents)}
                      dueLabel={`Vencimento ${formatDate(item.dueDate)}`}
                    />
                  )}
                </div>
              </li>
            ))}
          </ul>
        </div>
      ) : null}

      {snapshot ? (
        <div className="patient-payments-block">
          <h3>Extrato de pagamentos realizados</h3>
          <p className="patient-muted patient-payments-hint">
            Meses agrupados pela data do pagamento confirmado, não pelo mês de cobertura do plano.
          </p>
          {Array.from(paidMonths, ([month, items]) => (
            <section
              key={month}
              className="patient-history-month"
              aria-label={`Pagamentos de ${month}`}
            >
              {/* CSS capitalize gave "Outubro De 2026"; only the first letter is upper case. */}
              <h4>{month.charAt(0).toUpperCase() + month.slice(1)}</h4>
              <ul className="patient-pay-list">
                {items.map((item, index) => (
                  <li
                    key={`paid-${item.installmentNumber}-${item.paidAt}-${index}`}
                    className="patient-pay-row"
                  >
                    <div className="patient-pay-row-main">
                      <strong>Parcela {item.installmentNumber}</strong>
                      <small>pago em {formatDate(item.paidAt)}</small>
                    </div>
                    <span className="patient-pay-amount">{formatCurrency(item.amountCents)}</span>
                    <span className="patient-chip" data-tone="success">
                      Confirmado
                    </span>
                  </li>
                ))}
              </ul>
            </section>
          ))}
          {!snapshot.paid.length ? (
            <p className="patient-muted text-sm">Nenhum pagamento confirmado no extrato.</p>
          ) : null}
        </div>
      ) : null}
    </section>
  );
}

function PatientAccountDeletionAction({ onSignOut }: { onSignOut: () => void }) {
  const [step, setStep] = useState<"idle" | "confirm" | "busy">("idle");
  const [result, setResult] = useState<PatientAccountDeletion | null>(null);
  const [failed, setFailed] = useState(false);
  if (result) {
    return (
      <div className="patient-profile-actions">
        <p role="status">{result.retentionNotice}</p>
        {result.resolution?.state === "COMPLETED" ? (
          <button className="patient-button-secondary" type="button" onClick={onSignOut}>
            <LogOut className="size-4" aria-hidden="true" /> Sair
          </button>
        ) : null}
      </div>
    );
  }
  const submit = async () => {
    setStep("busy");
    setFailed(false);
    try {
      setResult(await requestPatientAccountDeletion());
    } catch {
      setFailed(true);
      setStep("confirm");
    }
  };
  return (
    <div className="patient-profile-actions">
      {step === "idle" ? (
        <button
          className="patient-button-secondary"
          type="button"
          onClick={() => setStep("confirm")}
        >
          Excluir minha conta
        </button>
      ) : (
        <>
          <p>
            Seu pedido será registrado e a próxima tela mostra como ele ficou, com o valor se houver
            algo em aberto. Depois de concluída, a exclusão não pode ser desfeita.
          </p>
          <button
            className="patient-button-secondary"
            type="button"
            disabled={step === "busy"}
            onClick={() => void submit()}
          >
            Confirmar exclusão
          </button>
          <button
            className="patient-button-secondary"
            type="button"
            disabled={step === "busy"}
            onClick={() => setStep("idle")}
          >
            Cancelar
          </button>
        </>
      )}
      {failed ? <p role="alert">Não foi possível enviar o pedido. Tente novamente.</p> : null}
    </div>
  );
}

function NativePatientProfilePanel({
  dark,
  onThemeChange,
  onSignOut,
  accountError,
}: PatientProfilePanelProps) {
  const auth = usePatientAuth();
  const [email, setEmail] = useState("");
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    let active = true;
    void patientAuthRequest<{ email: string }>("/profile", { action: "read" })
      .then((value) => {
        if (active) setEmail(typeof value?.email === "string" ? value.email : "");
      })
      .catch(() => {
        if (active) setMessage("Não foi possível consultar o contato agora.");
      });
    return () => {
      active = false;
    };
  }, []);
  return (
    <div className="patient-profile-grid" role="group" aria-label="Perfil e preferências">
      <section className="patient-card" aria-labelledby="patient-contact-title">
        <span className="patient-icon" aria-hidden="true">
          <Mail className="size-5" />
        </span>
        <h2 id="patient-contact-title">Contato</h2>
        <form
          className="patient-settings-form"
          onSubmit={async (event) => {
            event.preventDefault();
            setBusy(true);
            setMessage("");
            try {
              await patientAuthRequest("/profile", { email });
              setMessage("Contato salvo. Seu acesso por WhatsApp não foi alterado.");
            } catch {
              setMessage("Não foi possível salvar o contato.");
            } finally {
              setBusy(false);
            }
          }}
        >
          <label className="patient-settings-label">
            E-mail de contato
            <input
              className="patient-settings-input"
              type="email"
              value={email}
              onChange={(event) => setEmail(event.target.value)}
            />
          </label>
          <div className="patient-settings-actions">
            <button type="submit" className="patient-button-secondary" disabled={busy}>
              Salvar contato
            </button>
          </div>
          {message ? <p role="status">{message}</p> : null}
        </form>
      </section>
      <section className="patient-card patient-pin-card" aria-label="PIN de acesso">
        <span className="patient-icon" aria-hidden="true">
          <KeyRound className="size-5" />
        </span>
        {/* The database takes a new PIN only within 10 minutes of a WhatsApp code: a form
            here failed with "já venceu" and no way forward. The login asks for the code first. */}
        <h2>PIN de acesso</h2>
        <p className="patient-muted">
          Para trocar o PIN, confirmamos primeiro pelo WhatsApp com um código.
        </p>
        <div className="patient-profile-actions">
          <Link className="patient-button-secondary" to="/login" state={{ changePin: true }}>
            <KeyRound className="size-4" aria-hidden="true" /> Trocar PIN
          </Link>
        </div>
      </section>
      <section className="patient-card" aria-labelledby="patient-privacy-title">
        <span className="patient-icon" aria-hidden="true">
          <FileText className="size-5" />
        </span>
        <h2 id="patient-privacy-title">Privacidade e seus dados</h2>
        <p className="patient-muted">
          Você pode pedir uma cópia, a correção ou a exclusão dos seus dados (LGPD). A exclusão
          respeita os prazos de guarda do prontuário e dos registros financeiros exigidos por lei e
          nunca é recusada por valor em aberto.
        </p>
        <div className="patient-profile-actions">
          <a
            className="patient-button-secondary"
            href={`mailto:${PATIENT_PRIVACY_CONTACT_EMAIL}?subject=${encodeURIComponent("Solicitação LGPD - Portal do paciente")}`}
          >
            Pedir cópia dos meus dados
          </a>
        </div>
        <PatientAccountDeletionAction onSignOut={onSignOut} />
        <p className="patient-profile-links">
          <a href={PATIENT_PRIVACY_POLICY_PATH} target="_blank" rel="noopener">
            Política de Privacidade
          </a>
          <a href={PATIENT_TERMS_OF_USE_PATH} target="_blank" rel="noopener">
            Termos de Uso
          </a>
        </p>
      </section>
      <section className="patient-card" aria-labelledby="patient-appearance-title">
        <span className="patient-icon" aria-hidden="true">
          {dark ? <Moon className="size-5" /> : <Sun className="size-5" />}
        </span>
        <h2 id="patient-appearance-title">Aparência</h2>
        <div className="patient-profile-actions">
          <button
            className={dark ? "patient-button-secondary" : "patient-button"}
            type="button"
            aria-pressed={!dark}
            onClick={() => onThemeChange(false)}
          >
            <Sun className="size-4" aria-hidden="true" /> Tema claro
          </button>
          <button
            className={dark ? "patient-button" : "patient-button-secondary"}
            type="button"
            aria-pressed={dark}
            onClick={() => onThemeChange(true)}
          >
            <Moon className="size-4" aria-hidden="true" /> Tema escuro
          </button>
        </div>
      </section>
      <section className="patient-card" aria-labelledby="patient-security-title">
        <span className="patient-icon" aria-hidden="true">
          <ShieldCheck className="size-5" />
        </span>
        <h2 id="patient-security-title">Segurança</h2>
        <p className="patient-muted">Bloqueie o portal neste aparelho ou saia da conta.</p>
        <div className="patient-profile-actions">
          <button
            className="patient-button-secondary"
            onClick={() => void auth?.lock().catch(() => undefined)}
          >
            <Lock className="size-4" aria-hidden="true" /> Bloquear acesso
          </button>
          <button className="patient-button-secondary" onClick={onSignOut}>
            <LogOut className="size-4" aria-hidden="true" /> Sair desta conta
          </button>
        </div>
        {accountError ? <p role="alert">{accountError}</p> : null}
      </section>
    </div>
  );
}

export function PatientProfilePanel(props: PatientProfilePanelProps) {
  return isPatientBffEnabled() ? (
    <NativePatientProfilePanel {...props} />
  ) : (
    <LegacyPatientProfilePanel {...props} />
  );
}

function LegacyPatientProfilePanel({
  user,
  dark,
  onThemeChange,
  onSignOut,
  accountError,
}: PatientProfilePanelProps) {
  const [passwordOpen, setPasswordOpen] = useState(false);
  const [contactOpen, setContactOpen] = useState(false);
  const [newPassword, setNewPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [contactEmail, setContactEmail] = useState("");
  const [passwordBusy, setPasswordBusy] = useState(false);
  const [contactBusy, setContactBusy] = useState(false);
  const [passwordError, setPasswordError] = useState<string | null>(null);
  const [contactError, setContactError] = useState<string | null>(null);
  const [passwordSuccess, setPasswordSuccess] = useState<string | null>(null);
  const [contactSuccess, setContactSuccess] = useState<string | null>(null);
  const [savedContactEmail, setSavedContactEmail] = useState("");
  const [savedContactEmailReady, setSavedContactEmailReady] = useState(false);
  const accountVersion = useRef(0);
  const contactLoadVersion = useRef(0);
  const mutationInFlight = useRef(false);
  const email = isSafePatientEmail(user?.email) ? user.email.trim() : null;
  const phone = isSafePatientPhone(user?.phone) ? user.phone.trim() : null;
  const metadataContactEmail = user?.user_metadata?.patient_contact_email;
  const displayedContactEmail = savedContactEmailReady
    ? savedContactEmail
    : typeof metadataContactEmail === "string" && isSafePatientEmail(metadataContactEmail)
      ? metadataContactEmail.trim()
      : "";
  const hasContactEmail = savedContactEmailReady
    ? Boolean(savedContactEmail)
    : Boolean(displayedContactEmail);

  useEffect(() => {
    const contactLoad = ++contactLoadVersion.current;
    accountVersion.current += 1;
    setSavedContactEmail("");
    setContactEmail("");
    setSavedContactEmailReady(false);
    setPasswordOpen(false);
    setContactOpen(false);
    setNewPassword("");
    setConfirmPassword("");
    setPasswordError(null);
    setContactError(null);
    setPasswordSuccess(null);
    setContactSuccess(null);
    if (user?.id) {
      void readPatientContactEmail(user.id)
        .then((contact) => {
          if (contactLoadVersion.current !== contactLoad) return;
          const safeContact = contact && isSafePatientEmail(contact) ? contact.trim() : "";
          setSavedContactEmail(safeContact);
          setContactEmail(safeContact);
          setSavedContactEmailReady(true);
        })
        .catch(() => {
          // Keep the auth-context metadata as a display fallback when the
          // current server profile cannot be fetched; never change access.
        });
    }
    return () => {
      contactLoadVersion.current += 1;
      accountVersion.current += 1;
    };
  }, [user?.id]);

  const closePassword = () => {
    setPasswordOpen(false);
    setNewPassword("");
    setConfirmPassword("");
    setPasswordError(null);
    setPasswordSuccess(null);
  };

  const closeContact = () => {
    setContactOpen(false);
    setContactEmail(savedContactEmail);
    setContactError(null);
    setContactSuccess(null);
  };

  const savePassword = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setPasswordError(null);
    setPasswordSuccess(null);
    if (newPassword.length < 12) {
      setPasswordError("A nova senha precisa ter pelo menos 12 caracteres.");
      return;
    }
    if (newPassword !== confirmPassword) {
      setPasswordError("As senhas não coincidem. Confira os dois campos.");
      return;
    }
    if (!user?.id || mutationInFlight.current) return;
    const version = accountVersion.current;
    mutationInFlight.current = true;
    setPasswordBusy(true);
    try {
      await updatePatientPassword(user.id, newPassword);
      if (version !== accountVersion.current) return;
      setPasswordSuccess("Senha alterada com sucesso.");
      setNewPassword("");
      setConfirmPassword("");
      setPasswordOpen(false);
    } catch (error) {
      if (version !== accountVersion.current) return;
      setPasswordError(
        error instanceof PatientAccountSettingsError
          ? error.message
          : "Não foi possível salvar esta alteração. Tente novamente.",
      );
    } finally {
      mutationInFlight.current = false;
      setPasswordBusy(false);
    }
  };

  const saveContactEmail = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setContactError(null);
    setContactSuccess(null);
    if (contactEmail.trim() && !isSafePatientEmail(contactEmail)) {
      setContactError("Informe um e-mail válido para contato.");
      return;
    }
    if (!user?.id || mutationInFlight.current) return;
    contactLoadVersion.current += 1;
    const version = accountVersion.current;
    mutationInFlight.current = true;
    setContactBusy(true);
    try {
      await updatePatientContactEmail(user.id, contactEmail);
      if (version !== accountVersion.current) return;
      setSavedContactEmail(contactEmail.trim());
      setSavedContactEmailReady(true);
      setContactSuccess(
        contactEmail.trim()
          ? "E-mail de contato salvo. Ele não altera seu acesso nem a recuperação da conta."
          : "E-mail de contato removido.",
      );
      setContactOpen(false);
    } catch (error) {
      if (version !== accountVersion.current) return;
      setContactError(
        error instanceof PatientAccountSettingsError
          ? error.message
          : "Não foi possível salvar esta alteração. Tente novamente.",
      );
    } finally {
      mutationInFlight.current = false;
      setContactBusy(false);
    }
  };

  const switchAccount = () => {
    if (mutationInFlight.current) return;
    accountVersion.current += 1;
    closePassword();
    closeContact();
    onSignOut();
  };

  return (
    <section className="patient-card" aria-labelledby="patient-profile-title">
      <p className="patient-eyebrow">Conta</p>
      <h2 id="patient-profile-title" className="mt-1 text-lg font-semibold">
        Perfil e preferências
      </h2>
      <p className="patient-muted mt-1 text-sm">Seus dados de acesso e a aparência do portal.</p>

      <div className="mt-5 space-y-3">
        {phone ? (
          <div className="patient-field flex items-center gap-3">
            <Phone className="size-4" aria-hidden="true" />
            <span className="text-sm">Telefone da conta: {phone}</span>
          </div>
        ) : null}
        <PatientPhoneChangeCard />
        {email ? (
          <div className="patient-field flex items-center gap-3">
            <Mail className="size-4" aria-hidden="true" />
            <span className="min-w-0 truncate text-sm">E-mail de acesso: {email}</span>
          </div>
        ) : null}
        {hasContactEmail ? (
          <div className="patient-field flex items-center gap-3">
            <Mail className="size-4" aria-hidden="true" />
            <span className="min-w-0 truncate text-sm">
              E-mail de contato: {displayedContactEmail}
            </span>
          </div>
        ) : null}
        {!phone && !email && !hasContactEmail ? (
          <p className="patient-muted text-sm">Nenhum contato disponível para exibição segura.</p>
        ) : null}
      </div>

      <div className="mt-6 grid gap-3 sm:grid-cols-2">
        <div>
          <button
            className="patient-button-secondary w-full"
            type="button"
            aria-expanded={passwordOpen}
            onClick={() => {
              if (passwordOpen) closePassword();
              else {
                setPasswordError(null);
                setPasswordSuccess(null);
                setPasswordOpen(true);
              }
            }}
          >
            Trocar senha
          </button>
          {passwordOpen ? (
            <form className="patient-settings-form mt-3 space-y-3" onSubmit={savePassword}>
              <label className="patient-settings-label">
                Nova senha
                <input
                  className="patient-settings-input mt-1 w-full"
                  type="password"
                  autoComplete="new-password"
                  value={newPassword}
                  onChange={(event) => setNewPassword(event.target.value)}
                  minLength={12}
                  required
                />
              </label>
              <p className="patient-muted text-sm">Use pelo menos 12 caracteres.</p>
              <label className="patient-settings-label">
                Confirmar nova senha
                <input
                  className="patient-settings-input mt-1 w-full"
                  type="password"
                  autoComplete="new-password"
                  value={confirmPassword}
                  onChange={(event) => setConfirmPassword(event.target.value)}
                  minLength={12}
                  required
                />
              </label>
              {passwordError ? (
                <p role="alert" className="text-sm text-destructive">
                  {passwordError}
                </p>
              ) : null}
              <div className="patient-settings-actions flex flex-wrap gap-2">
                <button className="patient-button" type="submit" disabled={passwordBusy}>
                  {passwordBusy ? "Salvando…" : "Salvar nova senha"}
                </button>
                <button
                  className="patient-button-secondary"
                  type="button"
                  onClick={closePassword}
                  disabled={passwordBusy}
                >
                  Cancelar
                </button>
              </div>
            </form>
          ) : null}
          {passwordSuccess ? (
            <p role="status" className="mt-2 text-sm">
              {passwordSuccess}
            </p>
          ) : null}
        </div>

        <div>
          <button
            className="patient-button-secondary w-full"
            type="button"
            aria-expanded={contactOpen}
            onClick={() => {
              if (contactOpen) closeContact();
              else {
                setContactError(null);
                setContactSuccess(null);
                contactLoadVersion.current += 1;
                setContactEmail(
                  savedContactEmailReady
                    ? savedContactEmail
                    : typeof user?.user_metadata?.patient_contact_email === "string"
                      ? user.user_metadata.patient_contact_email
                      : "",
                );
                setContactOpen(true);
              }
            }}
          >
            {hasContactEmail ? "Alterar e-mail de contato" : "Cadastrar e-mail de contato"}
          </button>
          {contactOpen ? (
            <form className="patient-settings-form mt-3 space-y-3" onSubmit={saveContactEmail}>
              <label className="patient-settings-label">
                E-mail de contato (opcional)
                <input
                  className="patient-settings-input mt-1 w-full"
                  type="email"
                  autoComplete="off"
                  value={contactEmail}
                  onChange={(event) => setContactEmail(event.target.value)}
                />
              </label>
              <p className="patient-muted text-sm">
                Este e-mail é um dado opcional de contato e não foi verificado. Não altera seu login
                pelo CPF nem a recuperação da conta.
              </p>
              {contactError ? (
                <p role="alert" className="text-sm text-destructive">
                  {contactError}
                </p>
              ) : null}
              <div className="patient-settings-actions flex flex-wrap gap-2">
                <button className="patient-button" type="submit" disabled={contactBusy}>
                  {contactBusy ? "Salvando…" : "Salvar e-mail"}
                </button>
                {hasContactEmail ? (
                  <button
                    className="patient-button-secondary"
                    type="button"
                    onClick={() => setContactEmail("")}
                    disabled={contactBusy}
                  >
                    Remover e-mail
                  </button>
                ) : null}
                <button
                  className="patient-button-secondary"
                  type="button"
                  onClick={closeContact}
                  disabled={contactBusy}
                >
                  Cancelar
                </button>
              </div>
            </form>
          ) : null}
          {contactSuccess ? (
            <p role="status" className="mt-2 text-sm">
              {contactSuccess}
            </p>
          ) : null}
        </div>
      </div>

      <div className="mt-6">
        <h3 className="text-sm font-semibold">Aparência</h3>
        <div className="mt-3 flex flex-wrap gap-2" role="group" aria-label="Tema do portal">
          <button
            className={dark ? "patient-button-secondary" : "patient-button"}
            type="button"
            aria-pressed={!dark}
            onClick={() => onThemeChange(false)}
          >
            <Sun className="size-4" aria-hidden="true" /> Tema claro
          </button>
          <button
            className={dark ? "patient-button" : "patient-button-secondary"}
            type="button"
            aria-pressed={dark}
            onClick={() => onThemeChange(true)}
          >
            <Moon className="size-4" aria-hidden="true" /> Tema escuro
          </button>
        </div>
      </div>

      <div className="mt-6 border-t border-current/10 pt-5">
        {accountError ? (
          <p role="alert" className="mt-3 text-sm text-destructive">
            {accountError}
          </p>
        ) : null}
        <button
          className="patient-button-secondary mt-4"
          type="button"
          onClick={switchAccount}
          disabled={passwordBusy || contactBusy}
        >
          <LogOut className="size-4" aria-hidden="true" /> Trocar acesso
        </button>
      </div>
    </section>
  );
}
