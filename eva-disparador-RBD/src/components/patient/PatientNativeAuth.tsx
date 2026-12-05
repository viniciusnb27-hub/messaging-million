import { lazy, Suspense, useEffect, useRef, useState, type FormEvent, type ReactNode } from "react";
import { BrowserRouter, Link, Navigate, Route, Routes, useLocation } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import PatientSignupWizard from "@/components/patient/PatientSignupWizard";
import { PatientPinForm } from "@/components/patient/PatientPinForm";
import PatientCompanyPendingPage from "@/components/patient/PatientCompanyPendingPage";
import { usePatientAuth, type PatientSession } from "@/hooks/usePatientAuth";
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { loadPatientPortal } from "@/lib/patient-portal-prefetch";
import { MOBIMEDICAL_PLAN_SUPPORT_URL } from "@/lib/mobimedical-contact";
import { readPatientSignupPrefill } from "@/lib/patient-self-registration";
import {
  capturePortalHandoffToken,
  forgetPortalHandoff,
  redeemPortalHandoff,
  type PortalHandoffPrefill,
} from "@/lib/patient-portal-handoff";
import { patientEmergencyAutostartState } from "@/lib/patient-emergency-autostart";
import { patientLoginSafeError as safeError } from "@/lib/patient-login-errors";
import PatientLimitedFirstAccess from "@/components/patient/PatientLimitedFirstAccess";
import PatientPhoneEnrollment from "@/components/patient/PatientPhoneEnrollment";
import { isValidCpf } from "@/lib/patient-plan-selection";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import { patientOtpRefusalMessage, patientOtpSentMessage } from "@/lib/patient-otp-timing";
import {
  PatientPrivacyGate,
  PatientPrivacyPolicyLink,
  PatientPrivacyPolicyPage,
} from "@/components/patient/PatientPrivacyPolicy";
import {
  PatientTermsGate,
  PatientTermsOfUseLink,
  PatientTermsOfUsePage,
} from "@/components/patient/PatientTermsOfUse";
import { PatientAuthLayout, PatientLoadingScreen } from "@/components/patient/PatientAuthLayout";
import { PatientProposalPage } from "@/components/patient/PatientProposalPage";
import { PatientWhatsAppFloat } from "@/components/patient/PatientWhatsAppFloat";
import { takePendingProposal } from "@/lib/patient-proposal";

// Same loader as the prefetch on the patient host (see patient-portal-prefetch).
const Portal = lazy(loadPatientPortal);

// The server never says whether the CPF has an account or a reachable phone, so
// any refusal on the "send code" step gets this one answer: the support path is
// the Eva on WhatsApp, and the PIN is always created by the patient.
const CODE_NOT_SENT_MESSAGE =
  "Não foi possível enviar o código para este CPF. Confira o CPF; se o número de WhatsApp mudou ou você não recebe mensagens nele, fale com a Eva pelo WhatsApp. Se ainda não tem cadastro, toque em “Primeiro acesso”. O novo PIN é sempre você quem cria.";
const pinDigits = (value: string) => value.replace(/\D/g, "").slice(0, 4);

// Re-exported: the login, the sign-up wizard and the tests use the same form.
export { PatientPinForm };

type LoginStep = "landing" | "pin" | "whatsapp" | "verify" | "register";

export function PatientNativeLogin() {
  const auth = usePatientAuth();
  const location = useLocation();
  // "Trocar PIN" in the portal opens here signed in: the WhatsApp code comes
  // first (the database only accepts a new PIN within 10 minutes of it).
  const [changingPin, setChangingPin] = useState(
    () => (location.state as { changePin?: unknown } | null)?.changePin === true,
  );
  // /reset-password ("Recupere seu acesso") opens straight on "Esqueci meu PIN".
  const forgotPin = (location.state as { forgotPin?: unknown } | null)?.forgotPin === true;
  // The site's pre-registration opens /login?cadastro=1#h=<token>: the token leaves the address
  // bar on this first render and is exchanged once for the name and phone typed on the site.
  const [handoffToken] = useState(() => capturePortalHandoffToken());
  const [handoff, setHandoff] = useState<{ ready: boolean; prefill: PortalHandoffPrefill | null }>(
    () => ({ ready: !handoffToken, prefill: null }),
  );
  useEffect(() => {
    if (!handoffToken) return;
    let active = true;
    void redeemPortalHandoff(handoffToken).then((prefill) => {
      if (active) setHandoff({ ready: true, prefill });
    });
    return () => {
      active = false;
    };
  }, [handoffToken]);
  // The site's data is for this sign-up only: once it ends, is cancelled or turns into a login,
  // nothing of it is offered again (shared phones).
  const dropHandoff = () => {
    forgetPortalHandoff();
    setHandoff({ ready: true, prefill: null });
  };
  // "Iniciar consulta grátis agora" at the end of the sign-up: the home starts the PA.
  const [startConsultation, setStartConsultation] = useState(false);
  // "Começar" on the public plans page links to /login?cadastro=1: open the sign-up.
  const [step, setStep] = useState<LoginStep>(() =>
    changingPin || forgotPin
      ? "whatsapp"
      : new URLSearchParams(location.search).get("cadastro") === "1" || handoffToken
        ? "register"
        : "landing",
  );
  // Coming from the WhatsApp first-access link: CPF and name already typed there.
  const [prefill] = useState(() => readPatientSignupPrefill());
  const [cpf, setCpf] = useState(prefill.cpf ?? ""),
    [code, setCode] = useState(""),
    [pin, setPin] = useState("");
  // "reset" = "Esqueci meu PIN": the WhatsApp code is followed by a new PIN.
  const [purpose, setPurpose] = useState<"login" | "reset">(
    changingPin || forgotPin ? "reset" : "login",
  );
  const [resetting, setResetting] = useState(false);
  const [busy, setBusy] = useState(false),
    [error, setError] = useState(""),
    [info, setInfo] = useState("");
  // After a refused PIN the WhatsApp code becomes the main way in.
  const [pinRefused, setPinRefused] = useState(false);
  // A code may be requested again one minute after the last request.
  const [resendAt, setResendAt] = useState(0);
  const codeSentAt = resendAt ? resendAt - 60_000 : null;
  // Wrong tries of the current code (the database accepts 5).
  const [codeFailures, setCodeFailures] = useState(0);
  // The sign-up wizard created the account in this browser: it stays on screen
  // (PIN, Política, Termos, primeira consulta) instead of the signed-in branch.
  const [signupInProgress, setSignupInProgress] = useState(false);
  // A browser whose session is locked or expired goes straight to CPF + PIN
  // instead of the "Quero ser cliente" landing. Once only, so "Voltar" still works.
  const lockedBrowser = auth?.session.state === "locked";
  const skippedLanding = useRef(false);
  useEffect(() => {
    if (!lockedBrowser || skippedLanding.current) return;
    skippedLanding.current = true;
    setStep((current) => (current === "landing" ? "pin" : current));
  }, [lockedBrowser]);
  // Android's Back button inside the login used to leave the portal and lose
  // the step (CPF typed, code on its way). Each step gets a history entry on
  // the same URL, and Back returns to the previous step instead.
  const stepFromHistory = useRef(false);
  const currentStep = useRef(step);
  currentStep.current = step;
  useEffect(() => {
    if (stepFromHistory.current) {
      stepFromHistory.current = false;
      return;
    }
    if (step === "landing" && !window.history.state?.patientLoginStep) return;
    if (window.history.state?.patientLoginStep === step) return;
    window.history.pushState(
      { ...window.history.state, patientLoginStep: step },
      "",
      window.location.href,
    );
  }, [step]);
  useEffect(() => {
    const back = (event: PopStateEvent) => {
      const previous = (event.state as { patientLoginStep?: LoginStep } | null)?.patientLoginStep;
      const next = previous ?? "landing";
      if (next === currentStep.current) return;
      stepFromHistory.current = true;
      setError("");
      setInfo("");
      setStep(next);
    };
    window.addEventListener("popstate", back);
    return () => window.removeEventListener("popstate", back);
  }, []);
  // Seconds until "Reenviar código" works again, shown on the button itself.
  const [resendLeft, setResendLeft] = useState(0);
  useEffect(() => {
    if (step !== "verify") return;
    const tick = () => setResendLeft(Math.max(0, Math.ceil((resendAt - Date.now()) / 1000)));
    tick();
    const timer = window.setInterval(tick, 1000);
    return () => window.clearInterval(timer);
  }, [step, resendAt]);
  if (!auth) return null;
  // Old account without phone that came in with the e-mail code.
  if (auth.session.state === "phone_required") return <PatientPhoneEnrollment />;
  if (step === "register" && (signupInProgress || auth.session.state !== "authenticated")) {
    // The wizard reads its first values once: wait for the handoff (15 s at most).
    if (!handoff.ready)
      return (
        <PatientLoadingScreen>
          <p role="status">Preparando seu cadastro…</p>
        </PatientLoadingScreen>
      );
    return (
      <PatientAuthLayout>
        <main className="patient-auth-main patient-auth-main-flush">
          <PatientSignupWizard
            initialCpf={cpf}
            initialName={handoff.prefill?.fullName ?? prefill.fullName}
            initialPhone={handoff.prefill?.phone}
            fromHandoff={handoff.prefill !== null}
            onCancel={() => {
              dropHandoff();
              setSignupInProgress(false);
              setStep("landing");
            }}
            onExistingAccess={(typedCpf) => {
              dropHandoff();
              setSignupInProgress(false);
              setCpf(typedCpf);
              setPurpose("login");
              setCode("");
              setPin("");
              setError("");
              setInfo("");
              setStep("whatsapp");
            }}
            onStarted={() => setSignupInProgress(true)}
            // Signed in with the PIN: the branch below opens /cliente/saude.
            onFinished={(next) => {
              dropHandoff();
              setStartConsultation(next?.startConsultation === true);
              setSignupInProgress(false);
            }}
            onPinCodeExpired={() => {
              dropHandoff();
              setSignupInProgress(false);
              setPurpose("login");
              setCode("");
              setError("");
              setStep("whatsapp");
              void auth.signOut().catch(() => undefined);
            }}
          />
        </main>
      </PatientAuthLayout>
    );
  }
  const changeBeforeCode =
    changingPin && auth.session.state === "authenticated" && auth.session.pinConfigured;
  if (auth.session.state === "authenticated" && !changeBeforeCode) {
    if (auth.session.pinConfigured && !resetting)
      return (
        <Navigate
          to="/cliente/saude"
          replace
          state={startConsultation ? patientEmergencyAutostartState() : undefined}
        />
      );
    return (
      <PatientAuthLayout>
        <main className="patient-auth-main">
          <h1 className="text-2xl font-semibold">
            {resetting ? "Identidade confirmada" : "Acesso confirmado"}
          </h1>
          <p>
            {resetting
              ? "Agora escolha o novo PIN. Ele passa a valer em todos os aparelhos, e os outros aparelhos conectados serão desconectados."
              : "Para finalizar seu primeiro acesso, escolha um PIN de quatro números."}
          </p>
          <PatientPinForm
            reset={resetting}
            onSaved={() => setResetting(false)}
            onCodeExpired={() => {
              const nextPurpose = resetting ? "reset" : "login";
              setResetting(false);
              setStep("whatsapp");
              setPurpose(nextPurpose);
              setCode("");
              setError("");
              void auth.signOut().catch(() => undefined);
            }}
          />
          {resetting && auth.session.pinConfigured ? (
            <Button variant="outline" onClick={() => setResetting(false)}>
              Manter o PIN atual
            </Button>
          ) : (
            <Button variant="outline" onClick={() => void auth.signOut().catch(() => undefined)}>
              Sair
            </Button>
          )}
        </main>
      </PatientAuthLayout>
    );
  }
  const goTo = (next: LoginStep, nextPurpose: "login" | "reset" = purpose) => {
    setStep(next);
    setPurpose(nextPurpose);
    setPin("");
    setCode("");
    setError("");
    setInfo("");
  };
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setError("");
    setInfo("");
    if ((step === "pin" || step === "whatsapp") && !isValidCpf(cpf)) {
      setError("Informe um CPF válido com 11 números.");
      return;
    }
    setBusy(true);
    try {
      if (step === "pin") {
        if (!/^\d{4}$/.test(pin)) throw new Error("pin_format");
        const result = await patientAuthRequest<PatientSession>("/pin/login", { cpf, pin });
        setPin("");
        auth.accept(result);
      } else if (step === "whatsapp") {
        await patientAuthRequest("/otp/request", { identifier: cpf });
        setStep("verify");
        setResendAt(Date.now() + 60_000);
        setCodeFailures(0);
      } else if (step === "verify") {
        const result = await patientAuthRequest<PatientSession>("/otp/verify", { code, cpf });
        setCode("");
        if (purpose === "reset") setResetting(true);
        setChangingPin(false);
        auth.accept(result);
        await auth.refresh();
      }
    } catch (failure) {
      if (step === "pin") {
        setPin("");
        if (
          failure instanceof Error &&
          ["pin_invalid", "pin_locked", "pin_rate_limited"].includes(failure.message)
        )
          setPinRefused(true);
      }
      const codeRefused =
        step === "verify" &&
        failure instanceof Error &&
        failure.message === "authentication_required";
      if (codeRefused) setCodeFailures(codeFailures + 1);
      setError(
        failure instanceof Error && failure.message === "pin_format"
          ? "Informe o PIN de 4 números."
          : codeRefused
            ? patientOtpRefusalMessage(codeSentAt, codeFailures + 1)
            : step === "whatsapp" &&
                !(failure instanceof Error && failure.message === "patient_auth_unavailable")
              ? CODE_NOT_SENT_MESSAGE
              : safeError(failure),
      );
    } finally {
      setBusy(false);
    }
  };
  if (step === "landing")
    return (
      <PatientAuthLayout>
        <main className="patient-auth-main">
          <header>
            <p className="text-sm text-muted-foreground">MobiMedical · Portal do paciente</p>
            <h1 className="mt-2 text-2xl font-semibold">Bem-vindo ao Portal do paciente</h1>
          </header>
          <div className="grid gap-3">
            <Button type="button" className="w-full" onClick={() => goTo("pin", "login")}>
              Já sou cliente
            </Button>
            <Button
              type="button"
              variant="outline"
              className="w-full"
              onClick={() => setStep("register")}
            >
              Quero ser cliente
            </Button>
          </div>
          <div className="flex flex-wrap gap-4">
            <PatientPrivacyPolicyLink />
            <PatientTermsOfUseLink />
          </div>
        </main>
      </PatientAuthLayout>
    );
  const cpfField = (
    <label className="block">
      CPF
      <Input
        aria-label="CPF"
        autoComplete="username"
        inputMode="numeric"
        placeholder="000.000.000-00"
        aria-invalid={error ? true : undefined}
        aria-describedby={error ? "patient-login-error" : undefined}
        value={formatCpf(cpf)}
        onChange={(event) => setCpf(cpfDigits(event.target.value))}
        required
      />
    </label>
  );
  return (
    <PatientAuthLayout>
      <main className="patient-auth-main">
        <header>
          <p className="text-sm text-muted-foreground">MobiMedical · Portal do paciente</p>
          <h1 className="mt-2 text-2xl font-semibold">
            {step === "pin"
              ? "Entre com CPF e PIN"
              : step === "verify"
                ? "Digite o código recebido"
                : purpose === "reset"
                  ? changingPin
                    ? "Trocar PIN"
                    : "Esqueci meu PIN"
                  : "Entrar com código do WhatsApp"}
          </h1>
        </header>
        <form noValidate className="space-y-4" onSubmit={(event) => void submit(event)}>
          {step === "pin" ? (
            <>
              {cpfField}
              <label className="block">
                PIN de 4 números
                <Input
                  aria-label="PIN de 4 números"
                  autoComplete="current-password"
                  type="password"
                  inputMode="numeric"
                  pattern="[0-9]{4}"
                  maxLength={4}
                  value={pin}
                  onChange={(event) => setPin(pinDigits(event.target.value))}
                  required
                />
              </label>
              <p className="text-sm text-muted-foreground">
                O PIN funciona como uma senha fácil: vale em qualquer aparelho, junto com o seu CPF.
              </p>
            </>
          ) : step === "whatsapp" ? (
            <>
              <p>
                {purpose === "reset"
                  ? "Vamos enviar um código para o WhatsApp cadastrado (e, só como reserva, para o e-mail cadastrado, se houver). Depois de confirmar, você cria um novo PIN."
                  : "Vamos enviar um código para o WhatsApp cadastrado (e, só como reserva, para o e-mail cadastrado, se houver). No primeiro acesso, depois do código, você cria seu PIN."}
              </p>
              {cpfField}
            </>
          ) : (
            <>
              <p>
                Se houver uma conta com esse CPF, enviamos o código para o seu WhatsApp cadastrado
                (e, só como reserva, para o seu e-mail cadastrado, se houver). Ele é diferente do
                seu PIN. Se não chegar, você poderá solicitar outro.
              </p>
              <p className="text-sm text-muted-foreground">
                Conta antiga, criada sem celular? O código vai para o e-mail cadastrado. Se não
                chegar em alguns minutos, chame a equipe MobiMedical no WhatsApp para cadastrar o
                seu celular.
              </p>
              {codeSentAt !== null ? (
                <p aria-live="polite">{patientOtpSentMessage(codeSentAt)}</p>
              ) : null}
              <p className="text-sm text-muted-foreground">
                Se nenhum código chegar em alguns minutos, confira o CPF, toque em “Primeiro acesso”
                ou fale com a Eva pelo WhatsApp.
              </p>
              <label className="block">
                Código de 6 dígitos
                <Input
                  aria-label="Código de 6 dígitos"
                  autoComplete="one-time-code"
                  inputMode="numeric"
                  autoFocus
                  // No maxLength: a pasted "Seu código é 123456" keeps its 6 digits.
                  value={code}
                  aria-invalid={error ? true : undefined}
                  aria-describedby={error ? "patient-login-error" : undefined}
                  onChange={(event) => setCode(event.target.value.replace(/\D/g, "").slice(0, 6))}
                  required
                />
              </label>
            </>
          )}
          {error ? (
            <p id="patient-login-error" role="alert">
              {error}
            </p>
          ) : null}
          {info && !error ? <p role="status">{info}</p> : null}
          <Button type="submit" disabled={busy} className="w-full">
            {busy
              ? "Conferindo…"
              : step === "pin"
                ? "Entrar"
                : step === "verify"
                  ? "Confirmar código"
                  : "Receber código no WhatsApp"}
          </Button>
        </form>
        {step === "pin" ? (
          <div className="grid gap-3">
            {lockedBrowser && !error ? (
              <p role="status" className="text-sm">
                Por segurança, seu acesso neste aparelho expirou. Digite o PIN ou receba um código
                no WhatsApp para criar um novo.
              </p>
            ) : null}
            <Button
              type="button"
              variant={pinRefused || lockedBrowser ? "default" : "outline"}
              className="h-auto min-h-11 w-full whitespace-normal"
              disabled={busy}
              onClick={() => goTo("whatsapp", "reset")}
            >
              Receber código no WhatsApp e criar novo PIN
            </Button>
            <Button
              type="button"
              variant="outline"
              className="h-auto min-h-11 w-full whitespace-normal"
              disabled={busy}
              onClick={() => goTo("register")}
            >
              Primeiro acesso
            </Button>
          </div>
        ) : null}
        {step === "verify" ? (
          <Button
            variant="link"
            className="min-h-11"
            disabled={busy || resendLeft > 0}
            onClick={async () => {
              if (Date.now() < resendAt) {
                setError("Aguarde um minuto entre os pedidos de código.");
                return;
              }
              setBusy(true);
              try {
                await patientAuthRequest("/otp/request", { identifier: cpf });
                setCode("");
                setResendAt(Date.now() + 60_000);
                setCodeFailures(0);
                setError("");
                // The server never says whether the CPF is eligible, and it sends
                // at most 3 codes per hour: say both, so silence is not a dead end.
                setInfo(
                  "Pedimos um novo código. Use só o da mensagem mais recente. Se não chegar em alguns minutos, toque em “Primeiro acesso” ou fale com a Eva pelo WhatsApp: enviamos no máximo 3 códigos por hora.",
                );
              } catch (failure) {
                setError(safeError(failure));
              } finally {
                setBusy(false);
              }
            }}
          >
            {resendLeft > 0 ? `Reenviar código em ${resendLeft}s` : "Reenviar código"}
          </Button>
        ) : null}
        {!changingPin && (step === "verify" || step === "whatsapp") ? (
          <Button
            type="button"
            variant="outline"
            // The label is wider than a 375px screen: let it wrap instead of scrolling the page.
            className="h-auto min-h-11 w-full whitespace-normal"
            disabled={busy}
            onClick={() => {
              goTo("register");
            }}
          >
            Primeiro acesso: criar meu cadastro
          </Button>
        ) : null}
        {step === "verify" || step === "whatsapp" ? (
          <a
            className="block min-h-11 rounded-md border px-3 py-3 text-sm underline"
            href={MOBIMEDICAL_PLAN_SUPPORT_URL}
            target="_blank"
            rel="noreferrer"
          >
            Trocou de número ou o código não chega? Fale com a Eva pelo WhatsApp
          </a>
        ) : null}
        {changeBeforeCode ? (
          <Button
            type="button"
            variant="link"
            disabled={busy}
            onClick={() => setChangingPin(false)}
          >
            Manter o PIN atual
          </Button>
        ) : step === "whatsapp" || step === "verify" ? (
          <Button type="button" variant="link" disabled={busy} onClick={() => goTo("pin", "login")}>
            Voltar para CPF e PIN
          </Button>
        ) : (
          <Button type="button" variant="link" className="w-full" onClick={() => goTo("landing")}>
            Voltar ao início
          </Button>
        )}
        <p className="text-sm text-muted-foreground">
          Nunca compartilhe seu PIN nem os códigos recebidos no WhatsApp.
        </p>
        <div className="flex flex-wrap gap-4">
          <PatientPrivacyPolicyLink />
          <PatientTermsOfUseLink />
        </div>
      </main>
    </PatientAuthLayout>
  );
}

// "Aceitar e pagar" na proposta sem login: depois do login (e dos Termos), volta à proposta.
function PatientPendingProposalRedirect({ children }: { children: ReactNode }) {
  const [pending] = useState(() => takePendingProposal());
  if (pending) return <Navigate to={`/proposta/${pending}`} replace />;
  return <>{children}</>;
}

function PatientPortalRoute() {
  const auth = usePatientAuth();
  if (auth?.session.state !== "authenticated" || !auth.session.pinConfigured)
    return <Navigate to="/login" replace />;
  return (
    <PatientPrivacyGate>
      <PatientTermsGate>
        <PatientPendingProposalRedirect>
          {/* "Cadastrar empresa", "Trocar PIN" and "Bloquear acesso" live in the portal header. */}
          <Suspense
            fallback={
              <PatientLoadingScreen>
                <p role="status">Carregando portal…</p>
              </PatientLoadingScreen>
            }
          >
            <Portal
              companyPath="/cliente/empresa"
              changePin
              onLock={() => void auth.lock().catch(() => undefined)}
            />
          </Suspense>
        </PatientPendingProposalRedirect>
      </PatientTermsGate>
    </PatientPrivacyGate>
  );
}
function PatientCompanyRoute() {
  const auth = usePatientAuth();
  if (auth?.session.state !== "authenticated" || !auth.session.pinConfigured)
    return <Navigate to="/login" replace />;
  return (
    <PatientPrivacyGate>
      <PatientTermsGate>
        <PatientCompanyPendingPage />
      </PatientTermsGate>
    </PatientPrivacyGate>
  );
}
export function PatientNativeRoutes() {
  return (
    <BrowserRouter>
      <Routes>
        <Route path="/login" element={<PatientNativeLogin />} />
        <Route path="/cliente/saude" element={<PatientPortalRoute />} />
        <Route path="/cliente/empresa" element={<PatientCompanyRoute />} />
        <Route path="/privacidade" element={<PatientPrivacyPolicyPage />} />
        <Route path="/termos" element={<PatientTermsOfUsePage />} />
        <Route path="/proposta/:token" element={<PatientProposalPage />} />
        <Route path="/reset-password" element={<PatientRecoveryEntry />} />
        <Route path="/primeiro-acesso" element={<PatientLimitedFirstAccess />} />
        <Route path="/entrada-clinica" element={<PatientLimitedFirstAccess />} />
        <Route path="*" element={<Navigate to="/login" replace />} />
      </Routes>
      <PatientWhatsAppFloat />
    </BrowserRouter>
  );
}

function PatientRecoveryEntry({ clinical = false }: { clinical?: boolean }) {
  return (
    <PatientAuthLayout>
      <main className="patient-auth-main">
        <h1 className="text-2xl font-semibold">
          {clinical ? "Acesso ao portal do paciente" : "Recupere seu acesso"}
        </h1>
        <p>
          {clinical
            ? "Confirme seu acesso com o celular cadastrado para consultar o vínculo clínico. Este link, sozinho, não libera atendimento nem confirma uma consulta."
            : "Você não precisa recuperar uma senha. Na tela de acesso, use “Esqueci meu PIN”: enviamos um código ao WhatsApp cadastrado e você cria um novo PIN."}
        </p>
        <Link className="underline" to="/login" state={{ forgotPin: true }}>
          Confirmar pelo WhatsApp
        </Link>
      </main>
    </PatientAuthLayout>
  );
}
