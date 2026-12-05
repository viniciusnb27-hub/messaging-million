import { lazy, Suspense, useCallback, useEffect, useState, type ReactNode } from "react";
import { Button } from "@/components/ui/button";
import { usePatientAuth } from "@/hooks/usePatientAuth";
import { patientAuthRequest, patientDataRequest } from "@/lib/patient-auth-client";
import { MOBIMEDICAL_PLAN_SUPPORT_URL } from "@/lib/mobimedical-contact";
import { PATIENT_TERMS_OF_USE_PATH } from "@/lib/patient-terms-of-use";
import {
  PATIENT_PRIVACY_POLICY,
  PATIENT_PRIVACY_POLICY_PATH,
  patientPrivacyPolicyMatchesServer,
  type PatientPrivacyPolicyStatus,
} from "@/lib/patient-privacy-policy";
import {
  PatientAuthLayout,
  PatientGateFrame,
  PatientLoadingScreen,
} from "@/components/patient/PatientAuthLayout";

// react-markdown (and its unified/remark parser) only renders the legal text,
// so it loads on demand instead of in the patient portal entry bundle; the
// plain text shows until it arrives.
const ReactMarkdown = lazy(() => import("react-markdown"));

/** `standalone`: the public page, where the title is the page h1. */
export function PatientPrivacyPolicyDocument({
  standalone = false,
}: { standalone?: boolean } = {}) {
  return (
    <article className="space-y-3 text-sm leading-6">
      <Suspense
        fallback={<div className="whitespace-pre-wrap">{PATIENT_PRIVACY_POLICY.markdown}</div>}
      >
        <ReactMarkdown
          components={{
            h1: ({ children }) =>
              standalone ? (
                <h1 className="text-2xl font-semibold">{children}</h1>
              ) : (
                <h2 className="text-xl font-semibold">{children}</h2>
              ),
            h2: ({ children }) =>
              standalone ? (
                <h2 className="pt-2 text-base font-semibold">{children}</h2>
              ) : (
                <h3 className="pt-2 text-base font-semibold">{children}</h3>
              ),
            ul: ({ children }) => <ul className="list-disc space-y-1 pl-5">{children}</ul>,
            blockquote: ({ children }) => (
              <div role="note" className="rounded-lg border border-border bg-muted p-3">
                {children}
              </div>
            ),
          }}
        >
          {PATIENT_PRIVACY_POLICY.markdown}
        </ReactMarkdown>
      </Suspense>
    </article>
  );
}

export function PatientPrivacyPolicyLink({ className }: { className?: string }) {
  // A full page load keeps the public page outside the patient session.
  return (
    <a
      className={className ?? "text-sm underline"}
      href={PATIENT_PRIVACY_POLICY_PATH}
      target="_blank"
      rel="noopener"
    >
      Política de Privacidade
    </a>
  );
}

/** Public page at /privacidade on the patient host: no session needed. */
export function PatientPrivacyPolicyPage() {
  return (
    <PatientAuthLayout wide>
      <main className="patient-auth-main">
        <header>
          <p className="text-sm text-muted-foreground">MobiMedical · Portal do paciente</p>
        </header>
        <PatientPrivacyPolicyDocument standalone />
        <nav aria-label="Links do portal" className="patient-auth-links">
          <a href="/login">Ir para o Portal do paciente</a>
          <a href="/planos">Ver os planos</a>
          <a href={PATIENT_TERMS_OF_USE_PATH}>Termos de Uso</a>
        </nav>
      </main>
    </PatientAuthLayout>
  );
}

type GateState =
  | { kind: "loading" }
  | { kind: "error" }
  | { kind: "outdated" }
  | { kind: "required" }
  | { kind: "accepted" };

/**
 * Blocks the signed-in portal until the patient accepts the current Privacy
 * Policy version. The server decides which version is current; a version this
 * build does not ship (a stale tab) can only be fixed by reloading.
 */
export function PatientPrivacyGate({
  children,
  embedded = false,
  onAccepted,
}: {
  children?: ReactNode;
  /** Inside the sign-up wizard: no page frame, the wizard names the step. */
  embedded?: boolean;
  /** Called once the current version is accepted (now or before). */
  onAccepted?: () => void;
}) {
  const auth = usePatientAuth();
  const [state, setState] = useState<GateState>({ kind: "loading" });
  const [checked, setChecked] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const userId = auth?.session.user?.id ?? "";
  const load = useCallback(async () => {
    setState({ kind: "loading" });
    try {
      const status = await patientDataRequest<PatientPrivacyPolicyStatus>(
        "rpc",
        "eva_patient_privacy_policy_status",
        {},
      );
      if (!patientPrivacyPolicyMatchesServer(status)) setState({ kind: "outdated" });
      else {
        try {
          window.sessionStorage.removeItem("eva-patient-privacy-reloaded");
        } catch {
          // Storage may be unavailable; nothing to clear then.
        }
        setState({ kind: status.accepted === true ? "accepted" : "required" });
      }
    } catch {
      setState({ kind: "error" });
    }
  }, []);
  useEffect(() => {
    setChecked(false);
    setError("");
    if (userId) void load();
  }, [load, userId]);
  const accepted = state.kind === "accepted";
  useEffect(() => {
    if (accepted) onAccepted?.();
  }, [accepted, onAccepted]);
  const accept = async () => {
    if (!checked) {
      setError("Marque a caixa para confirmar que leu e aceita a Política de Privacidade.");
      return;
    }
    setBusy(true);
    setError("");
    try {
      await patientAuthRequest("/privacy/accept", {
        versionId: PATIENT_PRIVACY_POLICY.versionId,
        contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
        accepted: true,
      });
      setState({ kind: "accepted" });
    } catch (failure) {
      const code = failure instanceof Error ? failure.message : "";
      if (code === "policy_version_changed") await load();
      else if (code === "authentication_required") await auth?.refresh();
      else setError("Não foi possível registrar seu aceite. Tente novamente.");
    } finally {
      setBusy(false);
    }
  };
  if (state.kind === "accepted") return <>{children}</>;
  const leave = (
    <Button variant="outline" onClick={() => void auth?.signOut().catch(() => undefined)}>
      Sair
    </Button>
  );
  if (state.kind === "loading")
    return embedded ? (
      <p role="status">Conferindo a Política de Privacidade…</p>
    ) : (
      <PatientLoadingScreen>
        <p role="status">Conferindo a Política de Privacidade…</p>
      </PatientLoadingScreen>
    );
  // A reload fixes an old page; it cannot fix a server and a build that are
  // briefly out of step during a release. After one reload, say so instead
  // of offering "Recarregar" forever.
  let reloadedOnce = false;
  try {
    reloadedOnce = window.sessionStorage.getItem("eva-patient-privacy-reloaded") === "1";
  } catch {
    reloadedOnce = false;
  }
  const reload = () => {
    try {
      window.sessionStorage.setItem("eva-patient-privacy-reloaded", "1");
    } catch {
      // Without storage the next visit offers the reload again.
    }
    window.location.reload();
  };
  if (state.kind === "outdated" && reloadedOnce)
    return (
      <PatientGateFrame embedded={embedded}>
        <p role="alert">
          Estamos atualizando o portal. Tente de novo em alguns minutos. Se continuar, fale com a
          equipe MobiMedical.
        </p>
        <div className="flex flex-wrap gap-3">
          <Button onClick={() => void load()}>Tentar de novo</Button>
          <Button asChild variant="outline">
            <a href={MOBIMEDICAL_PLAN_SUPPORT_URL} target="_blank" rel="noreferrer">
              Falar no WhatsApp
            </a>
          </Button>
          {leave}
        </div>
      </PatientGateFrame>
    );
  if (state.kind === "error" || state.kind === "outdated")
    return (
      <PatientGateFrame embedded={embedded}>
        <p role="alert">
          {state.kind === "outdated"
            ? "A Política de Privacidade foi atualizada. Recarregue a página para ler a versão nova."
            : "Não foi possível carregar a Política de Privacidade."}
        </p>
        <div className="flex gap-3">
          <Button onClick={() => (state.kind === "outdated" ? reload() : void load())}>
            {state.kind === "outdated" ? "Recarregar" : "Tentar novamente"}
          </Button>
          {leave}
        </div>
      </PatientGateFrame>
    );
  return (
    <PatientGateFrame embedded={embedded} wide>
      <header className="space-y-2">
        {embedded ? null : (
          <>
            <p className="text-sm text-muted-foreground">MobiMedical · Portal do paciente</p>
            <h1 className="text-2xl font-semibold">Antes de continuar</h1>
          </>
        )}
        <p>
          Leia a Política de Privacidade do Portal do paciente. Para usar o portal, é preciso
          aceitá-la.
        </p>
      </header>
      <div
        className="max-h-[55vh] overflow-y-auto rounded-lg border border-border p-4"
        tabIndex={0}
        aria-label="Texto da Política de Privacidade"
      >
        <PatientPrivacyPolicyDocument />
      </div>
      <label className="flex items-start gap-3">
        <input
          type="checkbox"
          className="mt-1 h-4 w-4"
          checked={checked}
          onChange={(event) => setChecked(event.target.checked)}
        />
        <span>Li e aceito a Política de Privacidade</span>
      </label>
      {error ? <p role="alert">{error}</p> : null}
      <div className="flex flex-wrap gap-3">
        <Button disabled={!checked || busy} onClick={() => void accept()}>
          {busy ? "Registrando…" : "Aceitar e continuar"}
        </Button>
        {leave}
      </div>
    </PatientGateFrame>
  );
}
