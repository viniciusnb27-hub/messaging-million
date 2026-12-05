import { type FormEvent, useEffect, useMemo, useState } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { Button, buttonVariants } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { isTrivialPatientPin, PATIENT_PIN_RULE_TEXT } from "@/lib/patient-pin-policy";
import { rememberPatientSignupPrefill } from "@/lib/patient-self-registration";

// The plan and the PIX live in the full portal account, created with the same CPF
// and WhatsApp; the limited session stays open so the lead link is kept.
const SIGNUP_HREF = "/login?cadastro=1";
import { PatientAuthLayout } from "@/components/patient/PatientAuthLayout";

type LimitedSession = {
  state: "onboarding";
  limited: true;
  pinConfigured: boolean;
  unlocked: boolean;
  expiresAt: string;
  firstName?: string;
  /** This person already has a portal account: offer "Entrar", never the sign-up again. */
  hasAccount?: boolean;
};

type AuthView = "checking" | "identity" | "onboarding" | "unavailable" | "error";

const SIGNED_CHALLENGE_RE = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[A-Za-z0-9_-]{43}$/i;

function digits(value: string, maxLength: number): string {
  return value.replace(/\D/g, "").slice(0, maxLength);
}

function isValidFirstAccessCpf(value: string): boolean {
  const cpf = digits(value, 11);
  if (!/^\d{11}$/.test(cpf) || /^(\d)\1{10}$/.test(cpf)) return false;

  const digit = (length: number) => {
    const total = cpf
      .slice(0, length)
      .split("")
      .reduce((sum, current, index) => sum + Number(current) * (length + 1 - index), 0);
    const remainder = (total * 10) % 11;
    return remainder === 10 ? 0 : remainder;
  };

  return digit(9) === Number(cpf[9]) && digit(10) === Number(cpf[10]);
}

function limitedSession(value: unknown): LimitedSession | null {
  if (!value || typeof value !== "object") return null;
  const session = value as Partial<LimitedSession>;
  if (
    session.state !== "onboarding" ||
    session.limited !== true ||
    typeof session.pinConfigured !== "boolean" ||
    typeof session.unlocked !== "boolean" ||
    typeof session.expiresAt !== "string"
  )
    return null;
  return session as LimitedSession;
}

// A network or server failure is not a bad link: asking for a new one would not help.
function failureMessage(error: unknown) {
  return error instanceof Error && error.message === "patient_auth_unavailable"
    ? "O sistema está instável agora. Aguarde alguns minutos e tente de novo."
    : genericFailure();
}

function genericFailure() {
  return "Não foi possível confirmar este acesso. Peça um novo link pelo WhatsApp.";
}

/** A no-PHI first-access surface for a signed WhatsApp clinic handoff. */
export default function PatientLimitedFirstAccess() {
  const location = useLocation();
  const navigate = useNavigate();
  const challenge = useMemo(() => {
    const params = new URLSearchParams(location.search);
    const values = params.getAll("challenge");
    const value = values.length === 1 ? values[0].trim() : "";
    return SIGNED_CHALLENGE_RE.test(value) ? value : null;
  }, [location.search]);
  const [view, setView] = useState<AuthView>("checking");
  const [session, setSession] = useState<LimitedSession | null>(null);
  const [cpf, setCpf] = useState("");
  const [fullName, setFullName] = useState("");
  const [pin, setPin] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [consentAccepted, setConsentAccepted] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    let active = true;
    void patientAuthRequest<unknown>("/first-access/session")
      .then((result) => {
        if (!active) return;
        const current = limitedSession(result);
        if (current) {
          setSession(current);
          setFullName(current.firstName ?? "");
          setView("onboarding");
          if (location.search) navigate(location.pathname, { replace: true });
        } else if (
          result &&
          typeof result === "object" &&
          (result as { state?: unknown }).state === "unavailable"
        ) {
          setView(challenge ? "identity" : "unavailable");
        } else {
          setError(genericFailure());
          setView("error");
        }
      })
      .catch((failure) => {
        if (!active) return;
        setError(failureMessage(failure));
        setView("error");
      });
    return () => {
      active = false;
    };
    // The session cookie is checked once at entry. A URL change after redemption
    // must not restart the flow or replace the newly established limited session.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const acceptSession = (result: unknown) => {
    const next = limitedSession(result);
    if (!next) throw new Error("limited_session_unavailable");
    setSession(next);
    setFullName(next.firstName ?? fullName);
    setView("onboarding");
  };

  const redeem = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError("");
    const normalizedCpf = digits(cpf, 11);
    if (!challenge) {
      setView("unavailable");
      return;
    }
    if (!isValidFirstAccessCpf(normalizedCpf)) {
      setError("Informe um CPF válido com 11 dígitos.");
      return;
    }
    setBusy(true);
    try {
      const result = await patientAuthRequest<unknown>("/first-access/redeem", {
        challenge,
        cpf: normalizedCpf,
      });
      acceptSession(result);
      rememberPatientSignupPrefill({ cpf: normalizedCpf });
      setCpf("");
      navigate(location.pathname, { replace: true });
    } catch (failure) {
      setError(failureMessage(failure));
    } finally {
      setBusy(false);
    }
  };

  const createPin = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError("");
    const normalizedName = fullName.trim().replace(/\s+/g, " ");
    if (normalizedName.length < 3 || normalizedName.length > 120) {
      setError("Informe seu nome completo.");
      return;
    }
    if (!/^\d{4}$/.test(pin) || pin !== confirmation) {
      setError("Informe o mesmo PIN de quatro números nos dois campos.");
      return;
    }
    if (isTrivialPatientPin(pin)) {
      setError(`Esse PIN é fácil de adivinhar. ${PATIENT_PIN_RULE_TEXT}`);
      return;
    }
    if (!consentAccepted) {
      setError("Confirme a autorização para concluir o cadastro inicial.");
      return;
    }
    setBusy(true);
    try {
      const result = await patientAuthRequest<unknown>("/first-access/pin", {
        fullName: normalizedName,
        pin,
        confirmation,
        consentAccepted: true,
      });
      acceptSession(result);
      rememberPatientSignupPrefill({ fullName: normalizedName });
      setPin("");
      setConfirmation("");
    } catch (failure) {
      setError(failureMessage(failure));
    } finally {
      setBusy(false);
    }
  };

  const unlock = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    setError("");
    if (!/^\d{4}$/.test(pin)) {
      setError("Informe seu PIN de quatro números.");
      return;
    }
    setBusy(true);
    try {
      const result = await patientAuthRequest<unknown>("/first-access/unlock", { pin });
      acceptSession(result);
      setPin("");
    } catch {
      setError(
        "Não foi possível desbloquear este acesso. Confira o PIN ou peça um novo link pelo WhatsApp.",
      );
    } finally {
      setBusy(false);
    }
  };

  const logout = async () => {
    setBusy(true);
    setError("");
    try {
      const result = await patientAuthRequest<unknown>("/first-access/logout", {});
      setSession(null);
      setCpf("");
      setFullName("");
      setPin("");
      setConfirmation("");
      setConsentAccepted(false);
      setView(
        result &&
          typeof result === "object" &&
          (result as { state?: unknown }).state === "unavailable"
          ? "unavailable"
          : "error",
      );
      if (
        !result ||
        typeof result !== "object" ||
        (result as { state?: unknown }).state !== "unavailable"
      )
        setError(genericFailure());
    } catch {
      setError(genericFailure());
      setView("error");
    } finally {
      setBusy(false);
    }
  };

  return (
    <PatientAuthLayout>
      <main className="patient-auth-main">
        <header className="space-y-2">
          <p className="text-sm text-muted-foreground">MobiMedical · primeiro acesso</p>
          <h1 className="text-2xl font-semibold">Acesso inicial pelo WhatsApp</h1>
        </header>

        {view === "checking" ? <p role="status">Conferindo este acesso…</p> : null}

        {view === "identity" ? (
          <form className="space-y-4" onSubmit={(event) => void redeem(event)}>
            <p>Confirme seu CPF para continuar pelo link temporário recebido no WhatsApp.</p>
            <label className="block">
              CPF
              <Input
                aria-label="CPF"
                autoComplete="off"
                inputMode="numeric"
                maxLength={14}
                value={cpf}
                onChange={(event) => setCpf(digits(event.target.value, 11))}
                required
              />
            </label>
            {error ? <p role="alert">{error}</p> : null}
            <Button type="submit" className="w-full" disabled={busy}>
              {busy ? "Confirmando…" : "Continuar"}
            </Button>
          </form>
        ) : null}

        {view === "onboarding" && session?.hasAccount ? (
          <section className="space-y-4" aria-label="Você já tem conta">
            <p>
              Você já tem conta no Portal MobiMedical. Entre com seu CPF e PIN, ou com o código
              enviado ao seu WhatsApp, para pedir sua consulta.
            </p>
            <a
              className={`${buttonVariants()} h-auto min-h-11 w-full whitespace-normal`}
              href="/login"
            >
              Entrar no Portal do paciente
            </a>
          </section>
        ) : null}

        {view === "onboarding" && session && !session.hasAccount && !session.pinConfigured ? (
          <form className="space-y-4" onSubmit={(event) => void createPin(event)}>
            <p>Informe seu nome e escolha um PIN de quatro números para este acesso inicial.</p>
            <label className="block">
              Nome completo
              <Input
                aria-label="Nome completo"
                autoComplete="name"
                value={fullName}
                onChange={(event) => setFullName(event.target.value)}
                maxLength={120}
                required
              />
            </label>
            <label className="block">
              PIN de 4 números
              <Input
                aria-label="PIN de 4 números"
                type="password"
                autoComplete="new-password"
                inputMode="numeric"
                pattern="[0-9]{4}"
                maxLength={4}
                value={pin}
                onChange={(event) => setPin(digits(event.target.value, 4))}
                required
              />
            </label>
            <label className="block">
              Repita o PIN
              <Input
                aria-label="Repita o PIN"
                type="password"
                autoComplete="new-password"
                inputMode="numeric"
                pattern="[0-9]{4}"
                maxLength={4}
                value={confirmation}
                onChange={(event) => setConfirmation(digits(event.target.value, 4))}
                required
              />
            </label>
            <label className="flex items-start gap-2 text-sm">
              <input
                aria-label="Autorizo o cadastro inicial"
                type="checkbox"
                checked={consentAccepted}
                onChange={(event) => setConsentAccepted(event.target.checked)}
              />
              <span>Autorizo o cadastro inicial com os dados informados.</span>
            </label>
            {error ? <p role="alert">{error}</p> : null}
            <Button type="submit" className="w-full" disabled={busy}>
              {busy ? "Salvando…" : "Confirmar cadastro inicial"}
            </Button>
          </form>
        ) : null}

        {view === "onboarding" &&
        !session?.hasAccount &&
        session?.pinConfigured &&
        !session.unlocked ? (
          <form className="space-y-4" onSubmit={(event) => void unlock(event)}>
            <p>Digite o PIN deste acesso temporário para continuar.</p>
            <label className="block">
              PIN de 4 números
              <Input
                aria-label="PIN de 4 números"
                type="password"
                autoComplete="current-password"
                inputMode="numeric"
                pattern="[0-9]{4}"
                maxLength={4}
                value={pin}
                onChange={(event) => setPin(digits(event.target.value, 4))}
                required
              />
            </label>
            {error ? <p role="alert">{error}</p> : null}
            <Button type="submit" className="w-full" disabled={busy}>
              {busy ? "Conferindo…" : "Desbloquear acesso inicial"}
            </Button>
          </form>
        ) : null}

        {view === "onboarding" &&
        !session?.hasAccount &&
        session?.pinConfigured &&
        session.unlocked ? (
          <section className="space-y-4" aria-label="Acesso inicial limitado">
            <p className="rounded-md border border-amber-500/30 bg-amber-500/10 p-3 text-sm">
              Cadastro inicial{session.firstName ? ` de ${session.firstName}` : ""} concluído. Falta
              um passo: crie sua conta no portal com o mesmo CPF e o seu WhatsApp para escolher o
              plano e pagar com PIX. Leva cerca de 1 minuto.
            </p>
            <a
              className={`${buttonVariants()} h-auto min-h-11 w-full whitespace-normal`}
              href={SIGNUP_HREF}
            >
              Criar minha conta e escolher o plano
            </a>
            <p className="text-sm text-muted-foreground">
              Este acesso inicial é limitado: ainda não mostra consultas nem pagamentos. O PIN dele
              vale só aqui; na conta do portal você cria o seu PIN de acesso.
            </p>
            {error ? <p role="alert">{error}</p> : null}
            <Button type="button" variant="outline" onClick={() => void logout()} disabled={busy}>
              Encerrar acesso inicial
            </Button>
          </section>
        ) : null}

        {view === "unavailable" ? (
          <section className="space-y-4">
            <p role="alert">
              Este link não é válido ou expirou. Você pode criar sua conta agora e escolher o plano,
              ou pedir um novo link pelo WhatsApp.
            </p>
            <a
              className={`${buttonVariants()} h-auto min-h-11 w-full whitespace-normal`}
              href={SIGNUP_HREF}
            >
              Criar minha conta e escolher o plano
            </a>
          </section>
        ) : null}
        {view === "unavailable" ||
        (view === "onboarding" && session?.unlocked && !session.hasAccount) ? (
          <a className="block text-sm underline" href="/login">
            Já tenho conta: entrar no Portal do paciente
          </a>
        ) : null}
        {view === "error" ? (
          <section className="space-y-3">
            <p role="alert">{error || genericFailure()}</p>
            <Button type="button" variant="outline" onClick={() => window.location.reload()}>
              Tentar novamente
            </Button>
          </section>
        ) : null}
      </main>
    </PatientAuthLayout>
  );
}
