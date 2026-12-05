import { type FormEvent, useEffect, useId, useLayoutEffect, useRef, useState } from "react";
import { ArrowLeft, LoaderCircle, MessageCircle, ShieldCheck, UserPlus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { PATIENT_SELF_REGISTRATION_CONSENT_VERSION } from "@/lib/patient-self-registration";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import { isValidCpf } from "@/lib/patient-plan-selection";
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

export type PatientSelfRegistrationIdentity = {
  fullName: string;
  cpf: string;
  phone: string;
  consentVersion: string;
};

export type PatientSelfRegistrationCompletion = PatientSelfRegistrationIdentity & {
  challenge: string;
  otp: string;
  password: string;
};

export type PatientSelfRegistrationRequestOptions = {
  challenge: string;
  resend: true;
};

type PatientSelfRegistrationFormProps = {
  passwordless?: boolean;
  cpfLabel?: string;
  initialCpf?: string;
  // Name typed on the WhatsApp first-access link, carried to the full sign-up.
  initialName?: string;
  onRequestOtp: (
    identity: PatientSelfRegistrationIdentity,
    options?: PatientSelfRegistrationRequestOptions,
  ) => Promise<{ challenge: string }>;
  onComplete: (input: PatientSelfRegistrationCompletion) => Promise<void>;
  onCancel: () => void;
  onExistingAccess?: (phone: string, cpf: string) => void;
};

type Step = "identity" | "verify" | "complete";

const GENERIC_ERROR =
  "Não foi possível concluir esta etapa. Confira os dados e tente novamente. Se o problema continuar, fale com a equipe MobiMedical.";
const RESEND_RESTART_MESSAGE =
  "Não foi possível confirmar o reenvio. Se você já concluiu seu cadastro, use Entrar com código. Caso contrário, aguarde um minuto e tente novamente.";
// Said only after the phone was confirmed by the code, never before.
const CPF_IN_USE_MESSAGE =
  "Este CPF já tem cadastro no sistema. Toque em “Já tenho cadastro: entrar com código”: o código vai para o WhatsApp já cadastrado. Se você trocou de número ou o código não chegar, fale com a equipe MobiMedical pelo WhatsApp.";
const NAME_INVALID_MESSAGE = "Informe seu nome completo.";
const CPF_INVALID_MESSAGE = "CPF inválido. Confira os 11 números e tente de novo.";
const PHONE_INVALID_MESSAGE =
  "Informe o celular com WhatsApp e DDD. Pode ser com ou sem o 9 na frente e com ou sem +55. Exemplo: (41) 99999-9999.";
const PHONE_LANDLINE_MESSAGE =
  "Este número parece ser de telefone fixo, que não recebe o código. Informe um celular com WhatsApp e DDD. Exemplo: (41) 99999-9999.";
const UNAVAILABLE_MESSAGE =
  "O sistema está instável agora. Aguarde alguns minutos e tente de novo.";
const REQUEST_UNAVAILABLE_MESSAGE =
  "Não foi possível solicitar o código agora. Tente novamente. Se você já fez o cadastro, use Entrar com código.";
// The patient BFF names a field it refused, so the form can say which to fix.
const REQUEST_ERRORS: Record<string, string> = {
  registration_name_invalid: NAME_INVALID_MESSAGE,
  registration_cpf_invalid: CPF_INVALID_MESSAGE,
  registration_phone_invalid: PHONE_INVALID_MESSAGE,
  registration_phone_landline: PHONE_LANDLINE_MESSAGE,
  patient_auth_unavailable: UNAVAILABLE_MESSAGE,
};
function digits(value: string, maxLength: number): string {
  return value.replace(/\D/g, "").slice(0, maxLength);
}

export default function PatientSelfRegistrationForm({
  onRequestOtp,
  onComplete,
  onCancel,
  onExistingAccess,
  passwordless = false,
  cpfLabel = "CPF",
  initialCpf = "",
  initialName = "",
}: PatientSelfRegistrationFormProps) {
  const id = useId();
  const [step, setStep] = useState<Step>("identity");
  const [fullName, setFullName] = useState(initialName);
  const [cpf, setCpf] = useState(() => digits(initialCpf, 11));
  const [phone, setPhone] = useState("");
  const phoneInputRef = useRef<HTMLInputElement>(null);
  const pendingPhoneCaret = useRef<number | null>(null);
  const [challenge, setChallenge] = useState("");
  const [otp, setOtp] = useState("");
  const [password, setPassword] = useState("");
  const [passwordConfirmation, setPasswordConfirmation] = useState("");
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  // The message sits below the form; on a phone it is often off-screen.
  const errorRef = useRef<HTMLParagraphElement>(null);
  useEffect(() => {
    if (error) errorRef.current?.scrollIntoView?.({ block: "nearest", behavior: "smooth" });
  }, [error]);
  const [resendFailed, setResendFailed] = useState(false);
  const [resendAvailableAt, setResendAvailableAt] = useState<number | null>(null);
  const [resendCooldown, setResendCooldown] = useState(0);
  // When the current code was requested (shown as "às HH:MM") and how many
  // times it was refused: together they say whether it is wrong or expired.
  const [sentAt, setSentAt] = useState<number | null>(null);
  const [failedAttempts, setFailedAttempts] = useState(0);
  const [now, setNow] = useState(() => Date.now());
  const [cpfInUse, setCpfInUse] = useState(false);
  // The last code requested in this tab. Sending the same data again (after
  // "Voltar") returns to that code instead of asking for another one.
  const lastRequest = useRef<{ key: string; challenge: string; sentAt: number } | null>(null);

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
    if (step !== "verify") return;
    const tick = () => {
      setNow(Date.now());
      if (resendAvailableAt !== null)
        setResendCooldown(Math.max(0, Math.ceil((resendAvailableAt - Date.now()) / 1000)));
    };
    tick();
    const interval = window.setInterval(tick, 1000);
    return () => window.clearInterval(interval);
  }, [resendAvailableAt, step]);

  const showVerify = (issuedChallenge: string, requestedAt: number) => {
    setChallenge(issuedChallenge);
    setSentAt(requestedAt);
    setFailedAttempts(0);
    setCpfInUse(false);
    setResendAvailableAt(Math.max(Date.now(), requestedAt + 60_000));
    setStep("verify");
  };

  const requestCode = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const normalizedName = fullName.trim().replace(/\s+/g, " ");
    const normalizedCpf = digits(cpf, 11);
    const whatsapp = patientWhatsAppPhone(phone);
    // The server answers an invalid identity with a neutral 202 and never sends
    // a code, so each field is checked here, while the patient can still fix it.
    if (normalizedName.length < 3 || !/\p{L}/u.test(normalizedName)) {
      setError(NAME_INVALID_MESSAGE);
      return;
    }
    if (!isValidCpf(normalizedCpf)) {
      setError(CPF_INVALID_MESSAGE);
      return;
    }
    if (!whatsapp.ok) {
      setError(whatsapp.reason === "landline" ? PHONE_LANDLINE_MESSAGE : PHONE_INVALID_MESSAGE);
      return;
    }
    if (!consent) {
      setError("Para continuar, confirme a autorização de uso dos dados para este cadastro.");
      return;
    }
    // "(41) 9234-5678" becomes "(41) 99234-5678" on screen too: the patient
    // sees the exact number the code goes to.
    const normalizedPhone = whatsapp.national;
    const key = `${normalizedName}|${normalizedCpf}|${normalizedPhone}`;
    setFullName(normalizedName);
    setCpf(normalizedCpf);
    setPhone(normalizedPhone);
    setError("");
    setResendFailed(false);
    const previous = lastRequest.current;
    if (
      passwordless &&
      previous?.key === key &&
      Date.now() - previous.sentAt < PATIENT_OTP_VALID_MS
    ) {
      showVerify(previous.challenge, previous.sentAt);
      return;
    }

    setBusy(true);
    let issuedChallenge = "";
    try {
      const result = await onRequestOtp({
        fullName: normalizedName,
        cpf: normalizedCpf,
        phone: normalizedPhone,
        consentVersion: PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
      });
      if (
        !result ||
        typeof result.challenge !== "string" ||
        !result.challenge.trim() ||
        (passwordless && result.challenge.startsWith("unavailable."))
      )
        throw new Error("invalid_challenge");
      issuedChallenge = result.challenge;
    } catch (failure) {
      if (passwordless)
        setError(
          (failure instanceof Error && REQUEST_ERRORS[failure.message]) ||
            REQUEST_UNAVAILABLE_MESSAGE,
        );
      // Keep the visible path neutral. The backend must also return a uniform
      // response and enforce OTP eligibility/rate limits server-side.
    } finally {
      if (issuedChallenge || !passwordless) {
        const requestedAt = Date.now();
        const shown = issuedChallenge || `unavailable.${crypto.randomUUID()}`;
        if (issuedChallenge) lastRequest.current = { key, challenge: shown, sentAt: requestedAt };
        showVerify(shown, requestedAt);
      }
      setBusy(false);
    }
  };

  const resendCode = async () => {
    if (
      busy ||
      resendCooldown > 0 ||
      !challenge.includes(".") ||
      (passwordless && challenge.startsWith("unavailable."))
    )
      return;
    setBusy(true);
    setError("");
    try {
      const result = await onRequestOtp(
        {
          fullName,
          cpf,
          phone,
          consentVersion: PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
        },
        { challenge, resend: true },
      );
      // A successful resend returns the same deterministic signed challenge.
      // Keep the original token if the API returned a privacy-preserving decoy.
      if (result.challenge === challenge) {
        const requestedAt = Date.now();
        setOtp("");
        setSentAt(requestedAt);
        setFailedAttempts(0);
        setResendAvailableAt(requestedAt + 60_000);
        setResendFailed(false);
        if (lastRequest.current?.challenge === challenge)
          lastRequest.current = { ...lastRequest.current, sentAt: requestedAt };
      } else {
        // The code already sent cannot be confirmed: "Voltar" asks for a new one.
        lastRequest.current = null;
        setError(passwordless ? RESEND_RESTART_MESSAGE : GENERIC_ERROR);
        setResendFailed(passwordless);
      }
    } catch {
      lastRequest.current = null;
      setError(passwordless ? RESEND_RESTART_MESSAGE : GENERIC_ERROR);
      setResendFailed(passwordless);
    } finally {
      setBusy(false);
    }
  };

  const completeRegistration = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const normalizedOtp = digits(otp, 6);
    if (
      normalizedOtp.length !== 6 ||
      (!passwordless && (password.length < 12 || password !== passwordConfirmation))
    ) {
      setError(
        normalizedOtp.length !== 6
          ? "Digite os 6 números do código que chegou no WhatsApp."
          : password !== passwordConfirmation
            ? "As senhas não coincidem. Confira e tente novamente."
            : GENERIC_ERROR,
      );
      return;
    }

    setBusy(true);
    setError("");
    setCpfInUse(false);
    try {
      await onComplete({
        challenge,
        fullName,
        cpf,
        phone,
        consentVersion: PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
        otp: normalizedOtp,
        password,
      });
      setPassword("");
      setPasswordConfirmation("");
      setOtp("");
      lastRequest.current = null;
      setStep("complete");
    } catch (failure) {
      const code = failure instanceof Error ? failure.message : "";
      if (code === "authentication_required") {
        const attempts = failedAttempts + 1;
        setFailedAttempts(attempts);
        setError(patientOtpRefusalMessage(sentAt, attempts));
      } else {
        setCpfInUse(code === "registration_cpf_in_use");
        setError(
          code === "registration_cpf_in_use"
            ? CPF_IN_USE_MESSAGE
            : code === "patient_auth_unavailable"
              ? UNAVAILABLE_MESSAGE
              : GENERIC_ERROR,
        );
      }
    } finally {
      setBusy(false);
    }
  };
  const waitingTooLong = sentAt !== null && now - sentAt >= PATIENT_OTP_DELIVERY_MS;

  return (
    <section
      className="mx-auto w-full max-w-lg rounded-2xl border border-border bg-card p-5 shadow-sm sm:p-8"
      aria-labelledby={`${id}-title`}
    >
      <div className="mb-6 flex items-start gap-3">
        <span className="grid size-12 shrink-0 place-items-center rounded-xl bg-primary/10 text-primary">
          {step === "complete" ? (
            <ShieldCheck aria-hidden="true" className="size-6" />
          ) : (
            <UserPlus aria-hidden="true" className="size-6" />
          )}
        </span>
        <div>
          <h1 id={`${id}-title`} className="text-xl font-semibold leading-tight sm:text-2xl">
            {step === "complete" ? "Cadastro recebido" : "Crie seu acesso MobiMedical"}
          </h1>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            {step === "identity"
              ? "Faça seu cadastro por aqui. Você não precisa ter e-mail para continuar."
              : step === "verify"
                ? passwordless
                  ? "Confirme seu celular para criar seu cadastro."
                  : "Confirme seu celular e escolha uma senha para acessar o portal."
                : passwordless
                  ? "Cadastro criado. Volte ao portal para confirmar o acesso pelo WhatsApp e, se quiser, criar seu PIN."
                  : "Seu acesso foi criado. Use o celular confirmado e a senha para entrar no portal."}
          </p>
        </div>
      </div>

      {step === "identity" ? (
        // noValidate: a phone browser blocks a "required" field with a bubble that may not
        // show; the checks in requestCode always answer in Portuguese, next to the button.
        <form noValidate className="space-y-4" onSubmit={(event) => void requestCode(event)}>
          <div className="space-y-2">
            <label htmlFor={`${id}-name`} className="text-sm font-medium">
              Nome completo
            </label>
            <Input
              id={`${id}-name`}
              autoComplete="name"
              value={fullName}
              onChange={(event) => setFullName(event.target.value)}
              maxLength={160}
              disabled={busy}
              required
            />
          </div>
          <div className="space-y-2">
            <label htmlFor={`${id}-cpf`} className="text-sm font-medium">
              {cpfLabel}
            </label>
            <Input
              id={`${id}-cpf`}
              inputMode="numeric"
              autoComplete="off"
              value={formatCpf(cpf)}
              onChange={(event) => setCpf(cpfDigits(event.target.value))}
              maxLength={14}
              placeholder="000.000.000-00"
              disabled={busy}
              required
            />
          </div>
          <div className="space-y-2">
            <label htmlFor={`${id}-phone`} className="text-sm font-medium">
              Celular com DDD
            </label>
            <Input
              id={`${id}-phone`}
              ref={phoneInputRef}
              type="tel"
              inputMode="tel"
              autoComplete="tel"
              value={formatPatientPhone(phone)}
              onChange={(event) => {
                const input = event.currentTarget;
                const raw = input.value;
                const caret = input.selectionStart ?? raw.length;
                pendingPhoneCaret.current = patientPhoneDigits(raw.slice(0, caret)).length;
                setPhone(patientPhoneDigits(raw));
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
                const next = `${phone.slice(0, removeIndex)}${phone.slice(removeIndex + 1)}`;
                pendingPhoneCaret.current =
                  event.key === "Backspace" ? removeIndex : ordinalBeforeCaret;
                setPhone(next);
              }}
              placeholder="(41) 99234-5678"
              disabled={busy}
              required
            />
            <p className="text-sm leading-5 text-muted-foreground">
              Enviaremos um código pelo WhatsApp, se este número puder ser usado. Você continua
              neste site para confirmar; não precisa abrir o WhatsApp.
            </p>
          </div>
          <label className="flex cursor-pointer items-start gap-3 rounded-lg border border-border p-3 text-sm leading-5">
            <input
              type="checkbox"
              className="mt-1 size-5 shrink-0 accent-primary focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
              checked={consent}
              onChange={(event) => setConsent(event.target.checked)}
              disabled={busy}
            />
            <span>
              Autorizo criar meu acesso básico ao Portal MobiMedical/EVA, confirmar meu celular e
              verificar a disponibilidade dos serviços. Entendo que o CPF informado não foi validado
              com a clínica e que confirmar o celular não comprova minha identidade nem garante
              direito ao atendimento. Autorizo também que a MobiMedical/EVA guarde por 5 anos,
              contados da data do meu cadastro, meu cadastro, mesmo que eu não conclua, meu celular,
              meu histórico de atendimento, minhas compras e minhas conversas, para segurança
              jurídica, para me ajudar a terminar o cadastro e para me oferecer outros serviços de
              saúde e planos. Posso revogar esta autorização, pedir acesso, correção, anonimização
              ou exclusão quando a lei permitir, ou parar de receber mensagens respondendo SAIR
              (veja os Termos de Uso e a Política de Privacidade).
            </span>
          </label>
          <Button type="submit" className="min-h-12 w-full text-base" disabled={busy}>
            {busy ? (
              <LoaderCircle aria-hidden="true" className="size-5 animate-spin" />
            ) : (
              <MessageCircle aria-hidden="true" className="size-5" />
            )}
            {busy ? "Solicitando código…" : "Continuar"}
          </Button>
        </form>
      ) : null}

      {step === "verify" ? (
        <form
          noValidate
          className="space-y-4"
          onSubmit={(event) => void completeRegistration(event)}
        >
          {sentAt !== null ? (
            <div
              aria-live="polite"
              className="rounded-lg border border-border p-3 text-sm leading-5"
            >
              <p>
                Celular informado: <strong>{formatPatientPhone(phone)}</strong>.
              </p>
              <p className="mt-1">{patientOtpSentMessage(sentAt)}</p>
            </div>
          ) : null}
          <p className="rounded-lg bg-muted/50 p-3 text-sm leading-5 text-muted-foreground">
            {passwordless
              ? "Por privacidade, esta tela não diz se já existe cadastro. Se este CPF ou celular já tiver cadastro, o código chega no WhatsApp já cadastrado e serve para entrar: digite-o aqui mesmo, sem sair do portal."
              : "Para proteger sua privacidade, não informamos nesta tela se já existe um cadastro. Se o número puder ser confirmado, você receberá um código. Digite-o abaixo sem sair do portal."}
          </p>
          {waitingTooLong ? (
            <p className="text-sm leading-5 text-muted-foreground">
              Ainda não chegou? Confira se o celular acima está certo (toque em Voltar para
              corrigir), peça outro código logo abaixo
              {passwordless && onExistingAccess
                ? " ou, se você já tem cadastro, use “Já tenho cadastro”."
                : "."}
            </p>
          ) : null}
          <div className="space-y-2">
            <label htmlFor={`${id}-otp`} className="text-sm font-medium">
              Código de 6 dígitos
            </label>
            <Input
              id={`${id}-otp`}
              inputMode="numeric"
              autoComplete="one-time-code"
              value={otp}
              onChange={(event) => setOtp(digits(event.target.value, 6))}
              maxLength={6}
              placeholder="Digite o código"
              disabled={busy}
              required
            />
          </div>
          {!passwordless ? (
            <>
              <div className="space-y-2">
                <label htmlFor={`${id}-password`} className="text-sm font-medium">
                  Crie uma senha
                </label>
                <Input
                  id={`${id}-password`}
                  type="password"
                  autoComplete="new-password"
                  value={password}
                  onChange={(event) => setPassword(event.target.value)}
                  minLength={12}
                  maxLength={1024}
                  placeholder="Mínimo de 12 caracteres"
                  disabled={busy}
                  required
                />
              </div>
              <div className="space-y-2">
                <label htmlFor={`${id}-password-confirm`} className="text-sm font-medium">
                  Digite a senha novamente
                </label>
                <Input
                  id={`${id}-password-confirm`}
                  type="password"
                  autoComplete="new-password"
                  value={passwordConfirmation}
                  onChange={(event) => setPasswordConfirmation(event.target.value)}
                  minLength={12}
                  maxLength={1024}
                  disabled={busy}
                  required
                />
              </div>
            </>
          ) : null}
          <div className="grid gap-3 sm:grid-cols-2">
            <Button
              type="button"
              variant="outline"
              className="min-h-12 whitespace-normal"
              disabled={busy}
              onClick={() => {
                setError("");
                if (passwordless) {
                  setChallenge("");
                  setOtp("");
                  setResendAvailableAt(null);
                  setResendCooldown(0);
                  setResendFailed(false);
                }
                setStep("identity");
              }}
            >
              <ArrowLeft aria-hidden="true" className="size-4" />
              {passwordless && resendFailed ? "Voltar e solicitar um novo código" : "Voltar"}
            </Button>
            <Button type="submit" className="min-h-12 text-base" disabled={busy}>
              {busy ? <LoaderCircle aria-hidden="true" className="size-5 animate-spin" /> : null}
              {busy ? "Concluindo…" : "Criar meu acesso"}
            </Button>
          </div>
          <div className="text-center">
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
            <p className="text-sm leading-5 text-muted-foreground">
              Use sempre o código da mensagem mais recente. Há um limite de reenvios por segurança.
            </p>
          </div>
        </form>
      ) : null}

      {step === "complete" ? (
        <div className="space-y-4">
          <p
            role="status"
            className="rounded-lg border border-border bg-muted/40 p-4 text-sm leading-6"
          >
            {passwordless
              ? "Sua conta foi criada. Volte ao portal e confirme seu acesso pelo WhatsApp. Depois do código, você cria seu PIN."
              : "Sua conta do portal foi criada. Por enquanto, entre com o celular confirmado e a senha."}{" "}
            O CPF informado ainda não foi validado com a clínica e não libera serviços. O vínculo
            clínico será uma etapa separada; o pronto atendimento só aparecerá depois que ele for
            confirmado.
          </p>
          <Button type="button" className="min-h-12 w-full" onClick={onCancel}>
            Voltar ao portal
          </Button>
        </div>
      ) : null}

      {passwordless && onExistingAccess && step !== "complete" ? (
        <div className="mt-4 space-y-2">
          <p className="text-sm text-muted-foreground">
            Se você já concluiu o cadastro, não precisa cadastrar novamente para criar seu PIN.
          </p>
          <Button
            type="button"
            variant={cpfInUse ? "default" : "outline"}
            className="min-h-11 w-full whitespace-normal"
            disabled={busy}
            onClick={() => onExistingAccess(digits(phone, 15), digits(cpf, 11))}
          >
            Já tenho cadastro: entrar com código
          </Button>
        </div>
      ) : null}

      {error ? (
        <p
          className="mt-4 rounded-lg border border-destructive/40 bg-destructive/5 p-3 text-sm leading-5 text-destructive"
          ref={errorRef}
          role="alert"
          aria-live="polite"
        >
          {error}
        </p>
      ) : null}

      {step !== "complete" ? (
        <Button
          type="button"
          variant="ghost"
          className="mt-3 min-h-11 w-full"
          disabled={busy}
          onClick={onCancel}
        >
          Cancelar cadastro
        </Button>
      ) : null}
    </section>
  );
}
