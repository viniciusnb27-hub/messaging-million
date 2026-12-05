import {
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
  type FormEvent,
  type ReactNode,
} from "react";
import {
  ArrowLeft,
  Building2,
  CheckCircle2,
  LoaderCircle,
  MessageCircle,
  UserRound,
  Video,
} from "lucide-react";
import { PATIENT_PAID_PA_CONSENT_TEXT } from "@/lib/patient-emergency-autostart";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { usePatientAuth, type PatientSession } from "@/hooks/usePatientAuth";
import { patientAuthRequest, patientDataRequest } from "@/lib/patient-auth-client";
import {
  forgetPatientSignupPrefill,
  PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
} from "@/lib/patient-self-registration";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import {
  formatPatientPhone,
  patientPhoneCaretPosition,
  patientPhoneDigits,
  patientWhatsAppPhone,
} from "@/lib/patient-phone-format";
import {
  PATIENT_OTP_DELIVERY_MS,
  PATIENT_OTP_VALID_MS,
  patientOtpRefusalMessage,
  patientOtpSentMessage,
} from "@/lib/patient-otp-timing";
import {
  normalizePatientSignupName,
  PATIENT_SIGNUP_MESSAGES,
  patientSignupRecordPhoneMessage,
  patientSignupFieldError,
  patientSignupFirstInvalid,
  patientSignupPreviousStep,
  patientSignupProgress,
  patientSignupRequestError,
  patientSignupTrialActive,
  type PatientSignupField,
  type PatientSignupKind,
  type PatientSignupStep,
  type PatientSignupTrial,
} from "@/lib/patient-signup-wizard";
import PatientCompanyLookup, {
  type ConfirmedCompany,
} from "@/components/patient/PatientCompanyLookup";
import { PatientPinForm } from "@/components/patient/PatientPinForm";
import {
  PatientPrivacyGate,
  PatientPrivacyPolicyLink,
} from "@/components/patient/PatientPrivacyPolicy";
import { PatientTermsGate, PatientTermsOfUseLink } from "@/components/patient/PatientTermsOfUse";
import "./patient-signup.css";

type RegistrationResult = PatientSession & {
  completed?: boolean;
  existingAccount?: boolean;
  companyRequest?: { status?: string };
  companyRequestError?: boolean;
};
type ErrorField = PatientSignupField | "code" | "form";
type FieldErrorState = { field: ErrorField; message: string } | null;

export type PatientSignupWizardPreview = {
  step: PatientSignupStep;
  kind?: PatientSignupKind;
  fullName?: string;
  cpf?: string;
  phone?: string;
  consent?: boolean;
};

export type PatientSignupWizardProps = {
  initialCpf?: string;
  initialName?: string;
  /** National digits (DDD + number); confirmed only by the WhatsApp code, as typed numbers. */
  initialPhone?: string;
  /**
   * Name and phone came from the site's pre-registration (single-use handoff): a person
   * sign-up that opens on the CPF and goes from the CPF to the review. Everything stays
   * editable there ("Alterar"); the phone still needs the WhatsApp code.
   */
  fromHandoff?: boolean;
  /** "Voltar" on the first step: back to the portal entry. */
  onCancel: () => void;
  /** The data already has an account: sign in with the WhatsApp code. */
  onExistingAccess: (cpf: string) => void;
  /** The account now exists in this browser: keep the wizard on screen. */
  onStarted: () => void;
  /**
   * Everything done: open the portal. startConsultation: the patient tapped "Iniciar consulta
   * grátis agora" (first free consultation live), so the home starts the pronto atendimento.
   */
  onFinished: (next?: { startConsultation?: boolean }) => void;
  /** The confirmation behind /pin expired (over 10 minutes): new WhatsApp code. */
  onPinCodeExpired: () => void;
  /** Visual fixture only (tests/fixtures/patient-portal): open on this step. */
  preview?: PatientSignupWizardPreview;
};

const FIELD_STEP: Record<PatientSignupField, PatientSignupStep> = {
  name: "name",
  cpf: "cpf",
  phone: "phone",
  consent: "review",
};
const SESSION_STEPS: PatientSignupStep[] = ["pin", "privacy", "terms", "done"];

const digits = (value: string, maxLength: number) => value.replace(/\D/g, "").slice(0, maxLength);

export default function PatientSignupWizard({
  initialCpf = "",
  initialName = "",
  initialPhone = "",
  fromHandoff = false,
  onCancel,
  onExistingAccess,
  onStarted,
  onFinished,
  onPinCodeExpired,
  preview,
}: PatientSignupWizardProps) {
  const id = useId();
  const auth = usePatientAuth();
  // The site's handoff skips "Para quem é" (person), the name and the phone only when both are
  // valid; anything else opens the sign-up as usual, with whatever was prefilled.
  const [handoffPrefilled] = useState(
    () =>
      !preview &&
      fromHandoff &&
      patientSignupFieldError("name", {
        fullName: initialName,
        cpf: "",
        phone: "",
        consent: false,
      }) === null &&
      patientWhatsAppPhone(initialPhone).ok,
  );
  const [step, setStep] = useState<PatientSignupStep>(
    preview?.step ?? (handoffPrefilled ? "cpf" : "kind"),
  );
  const [kind, setKind] = useState<PatientSignupKind>(preview?.kind ?? "person");
  const [company, setCompany] = useState<ConfirmedCompany | null>(null);
  const [fullName, setFullName] = useState(
    () =>
      preview?.fullName ??
      (handoffPrefilled ? normalizePatientSignupName(initialName) : initialName),
  );
  const [cpf, setCpf] = useState(() => digits(preview?.cpf ?? initialCpf, 11));
  const [phone, setPhone] = useState(() => preview?.phone ?? patientPhoneDigits(initialPhone));
  const [consent, setConsent] = useState(preview?.consent ?? false);
  const [challenge, setChallenge] = useState("");
  const [otp, setOtp] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<FieldErrorState>(null);
  const [cpfInUse, setCpfInUse] = useState(false);
  // CPF already on record with another number (20261029460000): the code went to the number
  // on record, and only its last two digits are shown.
  const [recordPhoneTail, setRecordPhoneTail] = useState<string | null>(null);
  // "Alterar" on the review: the edited step returns to the review.
  const [editing, setEditing] = useState(false);
  const [sentAt, setSentAt] = useState<number | null>(preview?.step === "code" ? Date.now() : null);
  const [failedAttempts, setFailedAttempts] = useState(0);
  const [resendAvailableAt, setResendAvailableAt] = useState<number | null>(null);
  const [resendCooldown, setResendCooldown] = useState(0);
  const [resendFailed, setResendFailed] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  const [existingAccount, setExistingAccount] = useState(false);
  const [companyNotice, setCompanyNotice] = useState<"pending" | "error" | "unknown" | "">("");
  const [trial, setTrial] = useState<PatientSignupTrial | null | "loading">(null);
  // The last code requested in this tab. Sending the same data again (after
  // "Voltar") returns to that code instead of asking for another one.
  const lastRequest = useRef<{ key: string; challenge: string; sentAt: number } | null>(null);
  const headingRef = useRef<HTMLHeadingElement>(null);
  const fieldRef = useRef<HTMLInputElement>(null);
  const phoneInputRef = useRef<HTMLInputElement>(null);
  const pendingPhoneCaret = useRef<number | null>(null);
  const trialAsked = useRef(false);
  const firstRender = useRef(true);

  const cpfLabel = kind === "company" ? "CPF do responsável pelo cadastro" : "CPF";
  const sessionStep = SESSION_STEPS.includes(step);
  const progress = patientSignupProgress(kind, step);
  const errorId = `${id}-error`;

  // A new step: its field (or its title) gets the focus, so a screen reader
  // and the keyboard start on the question.
  useEffect(() => {
    if (firstRender.current) {
      firstRender.current = false;
      return;
    }
    (fieldRef.current ?? phoneInputRef.current ?? headingRef.current)?.focus();
  }, [step]);

  useLayoutEffect(() => {
    if (pendingPhoneCaret.current === null || !phoneInputRef.current) return;
    const position = patientPhoneCaretPosition(
      formatPatientPhone(phone),
      pendingPhoneCaret.current,
    );
    phoneInputRef.current.setSelectionRange(position, position);
    pendingPhoneCaret.current = null;
  }, [phone]);

  useEffect(() => {
    if (step !== "code") return;
    const tick = () => {
      setNow(Date.now());
      if (resendAvailableAt !== null)
        setResendCooldown(Math.max(0, Math.ceil((resendAvailableAt - Date.now()) / 1000)));
    };
    tick();
    const interval = window.setInterval(tick, 1000);
    return () => window.clearInterval(interval);
  }, [resendAvailableAt, step]);

  // "Sair" on a legal step signs out: the wizard has nothing left to do.
  const signedOut = sessionStep && !preview && auth?.session.state === "anonymous";
  useEffect(() => {
    if (signedOut) onCancel();
  }, [onCancel, signedOut]);

  const go = (next: PatientSignupStep) => {
    setError(null);
    setStep(next);
  };
  const values = { fullName, cpf, phone, consent };

  const nextAfter = (current: PatientSignupStep) => {
    if (editing && ["name", "cpf", "phone"].includes(current)) {
      setEditing(false);
      return "review" as const;
    }
    const order: Partial<Record<PatientSignupStep, PatientSignupStep>> = {
      kind: kind === "company" ? "company" : "name",
      company: "name",
      name: "cpf",
      // Phone from the site's handoff: shown on the review, where "Alterar" edits it.
      cpf:
        handoffPrefilled && kind === "person" && patientWhatsAppPhone(phone).ok
          ? "review"
          : "phone",
      phone: "review",
    };
    return order[current] ?? current;
  };

  const submitField = (event: FormEvent<HTMLFormElement>, field: "name" | "cpf" | "phone") => {
    event.preventDefault();
    const message = patientSignupFieldError(field, values);
    if (message) {
      setError({ field, message });
      return;
    }
    if (field === "name") setFullName(normalizePatientSignupName(fullName));
    if (field === "phone") {
      const whatsapp = patientWhatsAppPhone(phone);
      // "(41) 9234-5678" becomes "(41) 99234-5678" on screen too: the patient
      // sees the exact number the code goes to.
      if (whatsapp.ok) setPhone(whatsapp.national);
    }
    go(nextAfter(field));
  };

  const showCode = (issuedChallenge: string, requestedAt: number) => {
    setChallenge(issuedChallenge);
    setSentAt(requestedAt);
    setFailedAttempts(0);
    setCpfInUse(false);
    setOtp("");
    setResendAvailableAt(Math.max(Date.now(), requestedAt + 60_000));
    setResendFailed(false);
    go("code");
  };

  const identity = () => {
    const whatsapp = patientWhatsAppPhone(phone);
    return {
      fullName: normalizePatientSignupName(fullName),
      cpf: digits(cpf, 11),
      phone: whatsapp.ok ? whatsapp.national : phone,
      consentVersion: PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
    };
  };

  const requestCode = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    // The server answers an invalid identity with a neutral 202 and never sends
    // a code, so each field is checked here, while the patient can still fix it.
    const invalid = patientSignupFirstInvalid(values);
    if (invalid) {
      setError(invalid);
      if (invalid.field !== "consent") setStep(FIELD_STEP[invalid.field]);
      return;
    }
    const data = identity();
    const key = `${data.fullName}|${data.cpf}|${data.phone}`;
    setError(null);
    const previous = lastRequest.current;
    if (previous?.key === key && Date.now() - previous.sentAt < PATIENT_OTP_VALID_MS) {
      showCode(previous.challenge, previous.sentAt);
      return;
    }
    setBusy(true);
    try {
      const result = await patientAuthRequest<{ challenge: string; phoneTail?: string }>(
        "/registration/start",
        {
          ...data,
          consentAccepted: true,
        },
      );
      if (
        !result ||
        typeof result.challenge !== "string" ||
        !result.challenge.trim() ||
        result.challenge.startsWith("unavailable.")
      )
        throw new Error("invalid_challenge");
      const requestedAt = Date.now();
      lastRequest.current = { key, challenge: result.challenge, sentAt: requestedAt };
      showCode(result.challenge, requestedAt);
      setRecordPhoneTail(
        typeof result.phoneTail === "string" && /^\d{2}$/.test(result.phoneTail)
          ? result.phoneTail
          : null,
      );
    } catch (failure) {
      const code = failure instanceof Error ? failure.message : "";
      const fieldError = patientSignupRequestError(code);
      if (fieldError) {
        setStep(FIELD_STEP[fieldError.field]);
        setError(fieldError);
      } else
        setError({
          field: "form",
          message:
            code === "patient_auth_unavailable"
              ? PATIENT_SIGNUP_MESSAGES.unavailable
              : PATIENT_SIGNUP_MESSAGES.requestUnavailable,
        });
    } finally {
      setBusy(false);
    }
  };

  const resendCode = async () => {
    if (busy || resendCooldown > 0 || !challenge || challenge.startsWith("unavailable.")) return;
    setBusy(true);
    setError(null);
    try {
      const result = await patientAuthRequest<{ challenge: string }>("/registration/start", {
        ...identity(),
        consentAccepted: true,
        challenge,
        resend: true,
      });
      // A successful resend returns the same deterministic signed challenge.
      if (result.challenge === challenge) {
        const requestedAt = Date.now();
        setOtp("");
        setSentAt(requestedAt);
        setFailedAttempts(0);
        setResendAvailableAt(requestedAt + 60_000);
        setResendFailed(false);
        if (lastRequest.current?.challenge === challenge)
          lastRequest.current = { ...lastRequest.current, sentAt: requestedAt };
      } else throw new Error("resend_refused");
    } catch {
      // The code already sent cannot be confirmed: "Voltar" asks for a new one.
      lastRequest.current = null;
      setError({ field: "code", message: PATIENT_SIGNUP_MESSAGES.resendRestart });
      setResendFailed(true);
    } finally {
      setBusy(false);
    }
  };

  const completeRegistration = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const code = digits(otp, 6);
    if (code.length !== 6) {
      setError({ field: "code", message: PATIENT_SIGNUP_MESSAGES.codeFormat });
      return;
    }
    setBusy(true);
    setError(null);
    setCpfInUse(false);
    try {
      const result = await patientAuthRequest<RegistrationResult>("/registration/complete", {
        ...identity(),
        challenge,
        otp: code,
        ...(kind === "company" && company
          ? { companyCnpj: company.cnpj, companyDetails: company.details }
          : {}),
      });
      // "phone_required": the CPF was an old account without phone; it came
      // in by the e-mail code and now confirms a phone (the login shows it).
      if (
        result.completed !== true ||
        (result.state !== "authenticated" && result.state !== "phone_required")
      )
        throw new Error("registration_incomplete");
      if (kind === "company" && company)
        setCompanyNotice(
          result.companyRequestError
            ? "error"
            : result.companyRequest?.status === "PENDING_DOCUMENTS"
              ? "pending"
              : "unknown",
        );
      forgetPatientSignupPrefill();
      lastRequest.current = null;
      setOtp("");
      setExistingAccount(result.existingAccount === true);
      onStarted();
      auth?.accept(result);
      // Already had an account with a PIN: the code signed in, nothing to create.
      if (result.state === "authenticated" && result.pinConfigured === true) onFinished();
      else go("pin");
    } catch (failure) {
      const reason = failure instanceof Error ? failure.message : "";
      if (reason === "authentication_required") {
        const attempts = failedAttempts + 1;
        setFailedAttempts(attempts);
        setError({ field: "code", message: patientOtpRefusalMessage(sentAt, attempts) });
      } else {
        setCpfInUse(reason === "registration_cpf_in_use");
        setError({
          field: "code",
          message:
            reason === "registration_cpf_in_use"
              ? PATIENT_SIGNUP_MESSAGES.cpfInUse
              : reason === "patient_auth_unavailable"
                ? PATIENT_SIGNUP_MESSAGES.unavailable
                : PATIENT_SIGNUP_MESSAGES.generic,
        });
      }
    } finally {
      setBusy(false);
    }
  };

  const toTerms = useCallback(() => setStep("terms"), []);
  const toDone = useCallback(() => setStep("done"), []);

  // The first free consultation (20261028100000): asked once, when the
  // patient reaches the end. Any refusal only changes the text: the portal
  // shows the options it has.
  useEffect(() => {
    if (step !== "done" || trialAsked.current || existingAccount) return;
    trialAsked.current = true;
    setTrial("loading");
    patientDataRequest<PatientSignupTrial>("rpc", "eva_patient_clinic_trial_signup_grant", {})
      .then((result) => setTrial(result && typeof result === "object" ? result : null))
      .catch(() => setTrial(null));
  }, [existingAccount, step]);

  const back = () => {
    if (step === "kind") {
      onCancel();
      return;
    }
    if (editing) {
      setEditing(false);
      go("review");
      return;
    }
    const previous = patientSignupPreviousStep(kind, step);
    if (!previous) return;
    if (step === "code") {
      setChallenge("");
      setOtp("");
      setResendAvailableAt(null);
      setResendCooldown(0);
      setResendFailed(false);
    }
    go(previous);
  };

  // The phone's Back button (or the browser's) inside the sign-up goes one step
  // back, like "Voltar", instead of leaving the page and losing what was typed.
  // One extra history entry is kept while a step after the first, before the
  // code is confirmed, is on screen.
  const backRef = useRef(back);
  backRef.current = back;
  const historyGuard = !preview && !sessionStep && step !== "kind";
  useEffect(() => {
    if (!historyGuard) return;
    const guard = () =>
      window.history.pushState({ ...window.history.state, evaSignupStep: true }, "");
    guard();
    const onPop = () => {
      backRef.current();
      guard();
    };
    window.addEventListener("popstate", onPop);
    return () => {
      window.removeEventListener("popstate", onPop);
      if (window.history.state?.evaSignupStep) window.history.back();
    };
  }, [historyGuard]);

  const errorText = (field: ErrorField) => (error?.field === field ? error.message : "");
  const invalidProps = (field: ErrorField) =>
    errorText(field)
      ? { "aria-invalid": true as const, "aria-describedby": errorId }
      : { "aria-invalid": undefined };
  const alert = (field: ErrorField) =>
    errorText(field) ? (
      <p id={errorId} role="alert" aria-live="polite">
        {errorText(field)}
      </p>
    ) : null;

  const primary = (label: string, busyLabel?: string, icon?: ReactNode) => (
    <Button type="submit" className="patient-signup-cta" disabled={busy}>
      {busy ? <LoaderCircle aria-hidden="true" className="size-5 animate-spin" /> : icon}
      {busy && busyLabel ? busyLabel : label}
    </Button>
  );

  const actions = (cta: ReactNode) => (
    <div className="patient-signup-actions">
      {!sessionStep ? (
        <Button
          type="button"
          variant="outline"
          className="patient-signup-back"
          disabled={busy}
          onClick={back}
        >
          <ArrowLeft aria-hidden="true" className="size-4" />
          {step === "code" && resendFailed ? "Voltar e solicitar um novo código" : "Voltar"}
        </Button>
      ) : null}
      {cta}
    </div>
  );

  const firstName = normalizePatientSignupName(fullName).split(" ")[0] ?? "";
  const titles: Record<PatientSignupStep, string> = {
    kind: "Para quem é o cadastro?",
    company: "Qual é o CNPJ da empresa?",
    name:
      kind === "company" ? "Nome completo de quem faz o cadastro" : "Qual é o seu nome completo?",
    cpf: kind === "company" ? "CPF de quem faz o cadastro" : "Qual é o seu CPF?",
    phone: "Qual é o seu celular com WhatsApp?",
    review: "Confira seus dados",
    code: "Digite o código do WhatsApp",
    pin: "Crie seu PIN de acesso",
    privacy: "Política de Privacidade",
    terms: "Termos de Uso",
    done: firstName ? `Tudo pronto, ${firstName}!` : "Tudo pronto!",
  };
  const hints: Partial<Record<PatientSignupStep, string>> = {
    kind: "Você não precisa ter e-mail. Leva uns 2 minutos.",
    name: "Como está no seu documento.",
    cpf: "Usamos o CPF para entrar no portal, junto com o PIN que você vai criar.",
    phone:
      "Enviaremos um código pelo WhatsApp, se este número puder ser usado. Você continua neste site para confirmar; não precisa abrir o WhatsApp.",
    review: "Se algo estiver errado, toque em Alterar.",
    pin: "É com ele que você entra depois, em qualquer aparelho.",
  };

  const renderStep = () => {
    switch (step) {
      case "kind":
        return (
          <form
            noValidate
            onSubmit={(event) => {
              event.preventDefault();
              go(nextAfter("kind"));
            }}
          >
            {/* Named by the step title; a legend would take the patient legend style. */}
            <fieldset className="patient-signup-choices" aria-labelledby={`${id}-title`}>
              {(
                [
                  ["person", "Pessoa física", "Para você e, depois, sua família.", UserRound],
                  [
                    "company",
                    "Pessoa jurídica",
                    "Para a sua empresa. Você faz o cadastro como responsável.",
                    Building2,
                  ],
                ] as const
              ).map(([value, title, text, Icon]) => (
                <label
                  key={value}
                  className="patient-signup-choice"
                  data-checked={kind === value ? "true" : undefined}
                >
                  <input
                    type="radio"
                    name={`${id}-kind`}
                    value={value}
                    checked={kind === value}
                    onChange={() => {
                      setKind(value);
                      if (value === "person") setCompany(null);
                    }}
                  />
                  <span className="patient-signup-choice-icon" aria-hidden="true">
                    <Icon />
                  </span>
                  <span className="patient-signup-choice-text">
                    <strong>{title}</strong>
                    <span>{text}</span>
                  </span>
                </label>
              ))}
            </fieldset>
            {actions(primary("Continuar"))}
          </form>
        );
      case "company":
        // The lookup itself stays mounted (below) so "Voltar" keeps the review.
        return actions(null);
      case "name":
        return (
          <form noValidate onSubmit={(event) => submitField(event, "name")}>
            <label className="patient-signup-field" htmlFor={`${id}-name`}>
              Nome completo
            </label>
            <Input
              id={`${id}-name`}
              ref={fieldRef}
              className="patient-signup-input"
              autoComplete="name"
              value={fullName}
              maxLength={160}
              onChange={(event) => {
                setFullName(event.target.value);
                if (error?.field === "name") setError(null);
              }}
              {...invalidProps("name")}
            />
            {alert("name")}
            {actions(primary("Continuar"))}
          </form>
        );
      case "cpf":
        return (
          <form noValidate onSubmit={(event) => submitField(event, "cpf")}>
            <label className="patient-signup-field" htmlFor={`${id}-cpf`}>
              {cpfLabel}
            </label>
            <Input
              id={`${id}-cpf`}
              ref={fieldRef}
              className="patient-signup-input"
              inputMode="numeric"
              autoComplete="off"
              placeholder="000.000.000-00"
              maxLength={14}
              value={formatCpf(cpf)}
              onChange={(event) => {
                setCpf(cpfDigits(event.target.value));
                if (error?.field === "cpf") setError(null);
              }}
              {...invalidProps("cpf")}
            />
            {alert("cpf")}
            {actions(primary("Continuar"))}
          </form>
        );
      case "phone":
        return (
          <form noValidate onSubmit={(event) => submitField(event, "phone")}>
            <label className="patient-signup-field" htmlFor={`${id}-phone`}>
              Celular com DDD
            </label>
            <Input
              id={`${id}-phone`}
              ref={phoneInputRef}
              className="patient-signup-input"
              type="tel"
              inputMode="tel"
              autoComplete="tel"
              placeholder="(41) 99234-5678"
              value={formatPatientPhone(phone)}
              onChange={(event) => {
                const input = event.currentTarget;
                const raw = input.value;
                const caret = input.selectionStart ?? raw.length;
                pendingPhoneCaret.current = patientPhoneDigits(raw.slice(0, caret)).length;
                setPhone(patientPhoneDigits(raw));
                if (error?.field === "phone") setError(null);
              }}
              onKeyDown={(event) => {
                const input = event.currentTarget;
                const start = input.selectionStart ?? 0;
                const end = input.selectionEnd ?? start;
                if (start !== end) return;
                const deletingSeparator =
                  (event.key === "Backspace" && start > 0 && !/\d/.test(input.value[start - 1])) ||
                  (event.key === "Delete" &&
                    start < input.value.length &&
                    !/\d/.test(input.value[start]));
                if (!deletingSeparator) return;
                event.preventDefault();
                const ordinalBeforeCaret = patientPhoneDigits(input.value.slice(0, start)).length;
                const removeIndex =
                  event.key === "Backspace" ? ordinalBeforeCaret - 1 : ordinalBeforeCaret;
                if (removeIndex < 0 || removeIndex >= phone.length) return;
                pendingPhoneCaret.current =
                  event.key === "Backspace" ? removeIndex : ordinalBeforeCaret;
                setPhone(`${phone.slice(0, removeIndex)}${phone.slice(removeIndex + 1)}`);
              }}
              {...invalidProps("phone")}
            />
            {alert("phone")}
            {actions(primary("Continuar"))}
          </form>
        );
      case "review":
        return (
          <form noValidate onSubmit={(event) => void requestCode(event)}>
            <dl className="patient-signup-summary">
              {(
                [
                  ...(kind === "company" && company
                    ? ([["Empresa", company.details.companyName, "company"]] as const)
                    : []),
                  ["Nome", normalizePatientSignupName(fullName), "name"],
                  [cpfLabel, formatCpf(cpf), "cpf"],
                  ["Celular", formatPatientPhone(phone), "phone"],
                ] as const
              ).map(([label, value, target]) => (
                <div key={label} className="patient-signup-summary-row">
                  <dt>{label}</dt>
                  <dd>{value}</dd>
                  <Button
                    type="button"
                    variant="link"
                    className="patient-signup-edit"
                    disabled={busy}
                    aria-label={`Alterar ${label.toLowerCase()}`}
                    onClick={() => {
                      setEditing(target !== "company");
                      go(target);
                    }}
                  >
                    Alterar
                  </Button>
                </div>
              ))}
            </dl>
            <label
              className="patient-signup-consent"
              data-invalid={errorText("consent") ? "true" : undefined}
            >
              <input
                type="checkbox"
                checked={consent}
                disabled={busy}
                onChange={(event) => {
                  setConsent(event.target.checked);
                  if (error?.field === "consent") setError(null);
                }}
                {...invalidProps("consent")}
              />
              <span>
                Autorizo criar meu acesso básico ao Portal MobiMedical/EVA, confirmar meu celular e
                verificar a disponibilidade dos serviços. Entendo que o CPF informado não foi
                validado com a clínica e que confirmar o celular não comprova minha identidade nem
                garante direito ao atendimento. Autorizo também que a MobiMedical/EVA guarde por 5
                anos, contados da data do meu cadastro, meu cadastro, mesmo que eu não conclua, meu
                celular, meu histórico de atendimento, minhas compras e minhas conversas, para
                segurança jurídica, para me ajudar a terminar o cadastro e para me oferecer outros
                serviços de saúde e planos. Posso revogar esta autorização, pedir acesso, correção,
                anonimização ou exclusão quando a lei permitir, ou parar de receber mensagens
                respondendo SAIR (veja os Termos de Uso e a Política de Privacidade).
              </span>
            </label>
            {alert("consent")}
            <p className="patient-signup-note">
              No fim, você entra direto no portal. Se estiver disponível para você, a primeira
              consulta grátis já fica liberada (uma por CPF e por celular).
            </p>
            {alert("form")}
            {actions(
              primary(
                "Receber código no WhatsApp",
                "Solicitando código…",
                <MessageCircle aria-hidden="true" className="size-5" />,
              ),
            )}
          </form>
        );
      case "code": {
        const waitingTooLong = sentAt !== null && now - sentAt >= PATIENT_OTP_DELIVERY_MS;
        return (
          <form noValidate onSubmit={(event) => void completeRegistration(event)}>
            {sentAt !== null && recordPhoneTail ? (
              <div aria-live="polite" className="patient-signup-sent">
                <p>{patientSignupRecordPhoneMessage(recordPhoneTail)}</p>
                <p>{patientOtpSentMessage(sentAt)}</p>
              </div>
            ) : sentAt !== null ? (
              <div aria-live="polite" className="patient-signup-sent">
                <p>
                  Celular informado: <strong>{formatPatientPhone(phone)}</strong>.
                </p>
                <p>{patientOtpSentMessage(sentAt)}</p>
              </div>
            ) : null}
            <p className="patient-signup-note">
              Por privacidade, esta tela não diz se já existe cadastro. Se este CPF ou celular já
              tiver cadastro, o código chega no WhatsApp já cadastrado e serve para entrar: digite-o
              aqui mesmo, sem sair do portal.
            </p>
            {waitingTooLong ? (
              <p className="patient-signup-note">
                Ainda não chegou? Confira se o celular acima está certo (toque em Voltar para
                corrigir), peça outro código logo abaixo ou, se você já tem cadastro, use “Já tenho
                cadastro”.
              </p>
            ) : null}
            <label className="patient-signup-field" htmlFor={`${id}-otp`}>
              Código de 6 dígitos
            </label>
            <Input
              id={`${id}-otp`}
              ref={fieldRef}
              className="patient-signup-input patient-signup-code"
              inputMode="numeric"
              autoComplete="one-time-code"
              placeholder="Digite o código"
              maxLength={6}
              value={otp}
              disabled={busy}
              onChange={(event) => setOtp(digits(event.target.value, 6))}
              {...invalidProps("code")}
            />
            {alert("code")}
            {actions(primary("Criar meu acesso", "Concluindo…"))}
            <div className="patient-signup-resend">
              <Button
                type="button"
                variant="link"
                className="min-h-11 text-base"
                disabled={busy || resendCooldown > 0}
                onClick={() => void resendCode()}
              >
                {resendCooldown > 0
                  ? `Reenviar código em ${resendCooldown}s`
                  : "Não recebeu o código? Reenviar"}
              </Button>
              <p className="patient-signup-note">
                Use sempre o código da mensagem mais recente. Há um limite de reenvios por
                segurança.
              </p>
            </div>
          </form>
        );
      }
      case "pin":
        return (
          <div className="patient-signup-pin">
            {companyNotice ? <CompanyNotice notice={companyNotice} /> : null}
            <PatientPinForm
              heading={false}
              onSaved={() => (existingAccount ? onFinished() : go("privacy"))}
              onCodeExpired={onPinCodeExpired}
            />
          </div>
        );
      case "privacy":
        return <PatientPrivacyGate embedded onAccepted={toTerms} />;
      case "terms":
        return <PatientTermsGate embedded onAccepted={toDone} />;
      case "done": {
        const freeConsultation = trial !== "loading" && patientSignupTrialActive(trial);
        const consentNoteId = `${id}-pa-consent`;
        return (
          <div className="patient-signup-done">
            <span className="patient-signup-done-icon" aria-hidden="true">
              <CheckCircle2 />
            </span>
            {trial === "loading" ? (
              <p role="status">Liberando sua primeira consulta grátis…</p>
            ) : freeConsultation ? (
              <p role="status" className="patient-signup-trial">
                <strong>Sua primeira consulta grátis está liberada.</strong> Toque em “Iniciar
                consulta grátis agora” para falar com um médico por vídeo.
              </p>
            ) : (
              <p role="status">
                Seu acesso ao portal está pronto. No início você vê as opções de atendimento
                disponíveis para você.
              </p>
            )}
            {companyNotice ? <CompanyNotice notice={companyNotice} /> : null}
            {freeConsultation ? (
              <>
                {/* Starting is the consent (the same text the portal home quotes). */}
                <Button
                  type="button"
                  className="patient-signup-cta"
                  aria-describedby={consentNoteId}
                  onClick={() => onFinished({ startConsultation: true })}
                >
                  <Video aria-hidden="true" className="size-5" />
                  Iniciar consulta grátis agora
                </Button>
                <p id={consentNoteId} className="patient-signup-note">
                  Ao iniciar, você autoriza: “{PATIENT_PAID_PA_CONSENT_TEXT}”
                </p>
                <Button
                  type="button"
                  variant="outline"
                  className="patient-signup-cta"
                  onClick={() => onFinished()}
                >
                  Entrar no portal
                </Button>
              </>
            ) : (
              <Button
                type="button"
                className="patient-signup-cta"
                disabled={trial === "loading"}
                onClick={() => onFinished()}
              >
                Entrar no portal
              </Button>
            )}
          </div>
        );
      }
    }
  };

  return (
    <section className="patient-signup" aria-labelledby={`${id}-title`}>
      <div className="patient-signup-progress" aria-hidden={progress.done ? true : undefined}>
        <p>
          <span>
            {progress.done ? "Cadastro concluído" : `Passo ${progress.number} de ${progress.total}`}
          </span>
          <span>
            {Math.round(
              ((progress.done ? progress.total : progress.number - 1) / progress.total) * 100,
            )}
            %
          </span>
        </p>
        <div
          className="patient-signup-track"
          role="progressbar"
          aria-label="Andamento do cadastro"
          aria-valuemin={0}
          aria-valuemax={progress.total}
          aria-valuenow={progress.done ? progress.total : progress.number - 1}
        >
          <span
            style={{
              width: `${((progress.done ? progress.total : progress.number - 1) / progress.total) * 100}%`,
            }}
          />
        </div>
      </div>
      <header className="patient-signup-header">
        <h1 id={`${id}-title`} ref={headingRef} tabIndex={-1}>
          {titles[step]}
        </h1>
        {hints[step] ? <p>{hints[step]}</p> : null}
      </header>
      {kind === "company" && !sessionStep ? (
        <div hidden={step !== "company"}>
          <PatientCompanyLookup
            onConfirmed={(confirmed) => {
              setCompany(confirmed);
              if (confirmed) go("name");
            }}
          />
        </div>
      ) : null}
      {renderStep()}
      {!sessionStep ? (
        <div className="patient-signup-existing">
          <Button
            type="button"
            variant={cpfInUse ? "default" : "outline"}
            className="min-h-11 w-full whitespace-normal"
            disabled={busy}
            onClick={() => onExistingAccess(digits(cpf, 11))}
          >
            Já tenho cadastro: entrar com código
          </Button>
        </div>
      ) : null}
      {step !== "privacy" && step !== "terms" ? (
        <div className="patient-signup-links">
          <PatientPrivacyPolicyLink />
          <PatientTermsOfUseLink />
        </div>
      ) : null}
    </section>
  );
}

function CompanyNotice({ notice }: { notice: "pending" | "error" | "unknown" }) {
  return (
    <div role="status" className="patient-signup-company-notice">
      {notice === "pending"
        ? "Sua conta de paciente está ativa. A solicitação da empresa aguarda a conferência do contrato social mais recente para verificar o responsável legal. A empresa ainda não está aprovada nem libera atendimento ou gestão."
        : "Sua conta de paciente está ativa, mas não foi possível confirmar o status da solicitação de empresa. Depois de configurar o PIN, você poderá consultar ou reenviar a solicitação na página da empresa."}
    </div>
  );
}
