import { type FormEvent, useState } from "react";
import { Link, Navigate, useLocation, useNavigate } from "react-router-dom";
import {
  KeyRound,
  LoaderCircle,
  LockKeyhole,
  LogIn,
  Moon,
  Phone,
  Sun,
  UserPlus,
} from "lucide-react";
import { BrandMark, GlassCard, StatusBadge } from "@/components/eva";
import PatientSelfRegistrationForm, {
  type PatientSelfRegistrationCompletion,
  type PatientSelfRegistrationIdentity,
  type PatientSelfRegistrationRequestOptions,
} from "@/components/clinic/PatientSelfRegistrationForm";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useAuth } from "@/hooks/useAuth";
import { useTheme } from "@/hooks/useTheme";
import { supabase } from "@/integrations/supabase/client";
import { currentLoginSurface, patientLoginPath, type LoginSurface } from "@/lib/login-surface";
import { PATIENT_SELF_REGISTRATION_CONSENT_VERSION } from "@/lib/patient-self-registration";

const EVA_ORIGIN = "https://crm.yattatecnologia.com";
type AccessView = "find" | "password" | "recover-request" | "recover-confirm" | "enroll";

export function safeNextPath(search: string) {
  const requested = new URLSearchParams(search).get("next") || "/";
  if (!requested.startsWith("/")) return "/";
  const resolved = new URL(requested, EVA_ORIGIN);
  if (resolved.origin !== EVA_ORIGIN) return "/";
  const nextPath = `${resolved.pathname}${resolved.search}${resolved.hash}`;
  return ["/dashboard", "/dashboard/", "/crm", "/crm/"].includes(nextPath) ? "/" : nextPath;
}

function loginErrorMessage(error: Error | null) {
  if (!error) return null;
  if (error.message.includes("PASSWORD_RESET_REQUIRED"))
    return "Defina uma nova senha para continuar.";
  return error.message || "Não foi possível entrar. Confira os dados e tente novamente.";
}

export default function Login() {
  const { user, loading, signIn, requestPasswordRecovery, completePasswordRecovery } = useAuth();
  const { theme, setTheme } = useTheme();
  const location = useLocation();
  const navigate = useNavigate();
  // Presentation only: the patient host keeps the MobiMedical flow, every other
  // host (crm, localhost) is the EVA management login unless the person asks
  // for the patient flow with ?acesso=paciente. Auth stays untouched.
  const surface: LoginSurface = currentLoginSurface(location.search);
  const isPatient = surface === "patient";
  const [view, setView] = useState<AccessView>(isPatient ? "find" : "password");
  const [identifier, setIdentifier] = useState("");
  const [password, setPassword] = useState("");
  const [otp, setOtp] = useState("");
  const [recoveryChallenge, setRecoveryChallenge] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [error, setError] = useState<Error | null>(null);
  const nextPath = safeNextPath(location.search);

  if (!loading && user) return <Navigate to={nextPath} replace />;

  const show = (next: AccessView) => {
    setView(next);
    setMessage(null);
    setError(null);
  };

  const handleIdentifierContinue = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    setMessage(null);
    const digits = identifier.replace(/\D/g, "");
    if (!/^\d{10,15}$/.test(digits)) {
      setError(new Error("Informe CPF ou celular cadastrado."));
      return;
    }
    setIdentifier(digits);
    setView("password");
  };

  const handleLogin = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    setSubmitting(true);
    const result = await signIn(identifier, password);
    setSubmitting(false);
    if (result.error) return setError(result.error);
    navigate(nextPath, { replace: true });
  };

  const handleRecoveryRequest = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError(null);
    setSubmitting(true);
    const result = await requestPasswordRecovery(identifier);
    setSubmitting(false);
    if (result.error || !result.recoveryChallenge) return setError(result.error);
    setRecoveryChallenge(result.recoveryChallenge);
    setView("recover-confirm");
    setMessage("Se houver uma conta, o código de recuperação será enviado ao WhatsApp cadastrado.");
  };

  const handleRecoveryConfirm = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!recoveryChallenge) return;
    setError(null);
    setSubmitting(true);
    const result = await completePasswordRecovery(recoveryChallenge, otp, password);
    setSubmitting(false);
    if (result.error) return setError(result.error);
    setPassword("");
    setOtp("");
    setRecoveryChallenge(null);
    setMessage(
      "Senha atualizada. Se você acabou de criar o acesso, entre com o celular confirmado e a nova senha. Contas anteriores também podem usar o identificador já cadastrado.",
    );
    setView("password");
  };

  const handlePatientRegistrationStart = async (
    identity: PatientSelfRegistrationIdentity,
    options?: PatientSelfRegistrationRequestOptions,
  ) => {
    const { data, error: requestError } = await supabase.functions.invoke(
      "eva-patient-self-registration-start",
      {
        body: {
          ...identity,
          consentVersion: PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
          consentAccepted: true,
          ...(options ? { challenge: options.challenge, resend: options.resend } : {}),
        },
      },
    );
    if (requestError || typeof data?.challenge !== "string" || data.challenge.trim().length === 0) {
      throw new Error("patient_registration_unavailable");
    }
    return { challenge: data.challenge };
  };

  const handlePatientRegistrationComplete = async (
    registration: PatientSelfRegistrationCompletion,
  ) => {
    const { data, error: completionError } = await supabase.functions.invoke(
      "eva-patient-self-registration-complete",
      {
        body: {
          challenge: registration.challenge,
          fullName: registration.fullName,
          cpf: registration.cpf,
          phone: registration.phone,
          consentVersion: PATIENT_SELF_REGISTRATION_CONSENT_VERSION,
          otp: registration.otp,
          password: registration.password,
        },
      },
    );
    if (completionError || data?.completed !== true)
      throw new Error("patient_registration_unavailable");

    const result = await signIn(registration.phone, registration.password);
    if (result.error) {
      setIdentifier(registration.phone);
      setPassword("");
      setError(
        new Error("Não foi possível entrar automaticamente. Entre com seu celular e senha."),
      );
      setView("password");
      return;
    }
    navigate("/cliente/saude", { replace: true });
  };

  const busy = loading || submitting;
  const visibleMessage = loginErrorMessage(error) || message;

  return (
    <main className="flex min-h-svh items-center justify-center bg-background p-4 text-foreground sm:p-6">
      <GlassCard className="w-full max-w-md border-border bg-card p-6 text-card-foreground shadow-xl shadow-black/10 sm:p-8">
        <div className="space-y-6">
          {isPatient ? (
            <header className="flex flex-col items-center gap-4 text-center">
              <BrandMark compact subtitle="MobiMedical" />
              <StatusBadge tone="info">
                <Phone className="size-3.5" /> Acesso seguro
              </StatusBadge>
              <div className="space-y-2">
                <h1 className="text-2xl font-semibold tracking-tight text-foreground">
                  Acesse sua saúde
                </h1>
                <p className="text-sm leading-6 text-muted-foreground">
                  Informe seu CPF ou celular e depois sua senha. No cadastro novo, use o celular
                  confirmado; e-mail não é obrigatório.
                </p>
              </div>
            </header>
          ) : (
            <header className="flex flex-col items-center gap-4 text-center">
              <BrandMark compact />
              <StatusBadge tone="info">
                <LockKeyhole className="size-3.5" /> Acesso da equipe
              </StatusBadge>
              <div className="space-y-2">
                <h1 className="text-2xl font-semibold tracking-tight text-foreground">
                  Entrar na EVA
                </h1>
                <p className="text-sm leading-6 text-muted-foreground">
                  Use o e-mail e a senha da sua conta de gestão. CPF ou CNPJ cadastrados também
                  funcionam.
                </p>
              </div>
            </header>
          )}

          {isPatient ? (
            <div className="rounded-lg border border-border bg-muted p-4 text-sm leading-6 text-foreground">
              <strong>Como funciona?</strong> Informe o celular confirmado do seu cadastro novo ou o
              identificador que já usava antes. Depois, digite sua senha. A EVA não exibe dados de
              saúde antes da autenticação.
            </div>
          ) : null}

          {view === "find" ? (
            <form className="space-y-4" onSubmit={handleIdentifierContinue}>
              <div className="space-y-2">
                <Label htmlFor="eva-patient-identifier">CPF ou celular</Label>
                <Input
                  id="eva-patient-identifier"
                  value={identifier}
                  onChange={(event) => setIdentifier(event.target.value)}
                  autoComplete="username"
                  inputMode="numeric"
                  placeholder="Somente números"
                  disabled={busy}
                  required
                />
              </div>
              <Button type="submit" className="w-full" disabled={busy}>
                {submitting ? (
                  <LoaderCircle className="size-4 animate-spin" />
                ) : (
                  <Phone className="size-4" />
                )}
                Continuar
              </Button>
            </form>
          ) : null}

          {view === "password" ? (
            <form className="space-y-4" onSubmit={handleLogin}>
              <div className="space-y-2">
                <Label htmlFor="eva-login-identifier">
                  {isPatient ? "CPF, CNPJ, celular ou e-mail" : "E-mail, CPF ou CNPJ"}
                </Label>
                <Input
                  id="eva-login-identifier"
                  value={identifier}
                  onChange={(event) => setIdentifier(event.target.value)}
                  autoComplete="username"
                  inputMode={isPatient ? undefined : "email"}
                  placeholder={isPatient ? "CPF, CNPJ, celular ou e-mail" : "voce@empresa.com.br"}
                  disabled={busy}
                  required
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="eva-login-password">Senha</Label>
                <Input
                  id="eva-login-password"
                  type="password"
                  value={password}
                  onChange={(event) => setPassword(event.target.value)}
                  autoComplete="current-password"
                  placeholder="Sua senha"
                  disabled={busy}
                  required
                />
              </div>
              <Button type="submit" className="w-full" disabled={busy}>
                {submitting ? (
                  <LoaderCircle className="size-4 animate-spin" />
                ) : (
                  <LogIn className="size-4" />
                )}
                {submitting ? "Entrando..." : "Entrar"}
              </Button>
            </form>
          ) : null}

          {view === "recover-request" ? (
            <form className="space-y-4" onSubmit={handleRecoveryRequest}>
              <div className="space-y-2">
                <Label htmlFor="eva-recovery-identifier">CPF ou celular</Label>
                <Input
                  id="eva-recovery-identifier"
                  value={identifier}
                  onChange={(event) => setIdentifier(event.target.value)}
                  inputMode="numeric"
                  placeholder="Somente números"
                  disabled={busy}
                  required
                />
              </div>
              <Button type="submit" className="w-full" disabled={busy}>
                {submitting ? (
                  <LoaderCircle className="size-4 animate-spin" />
                ) : (
                  <Phone className="size-4" />
                )}{" "}
                Enviar código pelo WhatsApp
              </Button>
            </form>
          ) : null}

          {view === "recover-confirm" ? (
            <form className="space-y-4" onSubmit={handleRecoveryConfirm}>
              <div className="space-y-2">
                <Label htmlFor="eva-recovery-otp">Código recebido no WhatsApp</Label>
                <Input
                  id="eva-recovery-otp"
                  value={otp}
                  onChange={(event) => setOtp(event.target.value)}
                  inputMode="numeric"
                  maxLength={6}
                  placeholder="6 dígitos"
                  disabled={busy}
                  required
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="eva-recovery-password">Nova senha</Label>
                <Input
                  id="eva-recovery-password"
                  type="password"
                  value={password}
                  onChange={(event) => setPassword(event.target.value)}
                  autoComplete="new-password"
                  minLength={12}
                  placeholder="Mínimo de 12 caracteres"
                  disabled={busy}
                  required
                />
              </div>
              <Button type="submit" className="w-full" disabled={busy}>
                {submitting ? (
                  <LoaderCircle className="size-4 animate-spin" />
                ) : (
                  <KeyRound className="size-4" />
                )}{" "}
                Atualizar senha
              </Button>
            </form>
          ) : null}

          {view === "enroll" ? (
            <PatientSelfRegistrationForm
              onRequestOtp={handlePatientRegistrationStart}
              onComplete={handlePatientRegistrationComplete}
              onCancel={() => show("find")}
            />
          ) : null}

          {visibleMessage ? (
            <p
              role="status"
              className="rounded-md border border-border bg-muted px-3 py-2 text-sm text-foreground"
            >
              {visibleMessage}
            </p>
          ) : null}

          <nav className="space-y-2 border-t border-border pt-4" aria-label="Opções de acesso">
            {isPatient || view !== "password" ? (
              <Button
                type="button"
                variant={view === "password" ? "secondary" : "outline"}
                className="w-full"
                onClick={() => show("password")}
                disabled={busy}
              >
                <LockKeyhole className="size-4" />{" "}
                {isPatient ? "Já tenho senha" : "Voltar para entrar"}
              </Button>
            ) : null}
            <Button
              type="button"
              variant={view.startsWith("recover") ? "secondary" : "outline"}
              className="w-full"
              onClick={() => show("recover-request")}
              disabled={busy}
            >
              <KeyRound className="size-4" /> Recuperar senha pelo WhatsApp
            </Button>
            {isPatient ? (
              <>
                <Button
                  type="button"
                  variant={view === "find" ? "secondary" : "outline"}
                  className="w-full"
                  onClick={() => show("find")}
                  disabled={busy}
                >
                  <KeyRound className="size-4" /> Informar CPF ou celular
                </Button>
                <Button
                  type="button"
                  variant={view === "enroll" ? "secondary" : "ghost"}
                  className="w-full"
                  onClick={() => show("enroll")}
                  disabled={busy}
                >
                  <UserPlus className="size-4" /> Quero me cadastrar
                </Button>
              </>
            ) : (
              <Button asChild variant="ghost" className="w-full" disabled={busy}>
                <Link to={patientLoginPath(location.search)} onClick={() => show("find")}>
                  <UserPlus className="size-4" /> Sou paciente MobiMedical
                </Link>
              </Button>
            )}
          </nav>

          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="mx-auto flex text-muted-foreground"
            onClick={() => setTheme(theme === "light" ? "dark" : "light")}
          >
            {theme === "light" ? <Moon className="size-4" /> : <Sun className="size-4" />}
            {theme === "light" ? "Usar tema escuro" : "Usar tema claro"}
          </Button>
        </div>
      </GlassCard>
    </main>
  );
}
