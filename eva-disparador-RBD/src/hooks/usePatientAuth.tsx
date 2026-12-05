import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { useQueryClient } from "@tanstack/react-query";
import { useAuth } from "@/hooks/useAuth";
import { PatientLoadingScreen } from "@/components/patient/PatientAuthLayout";
import {
  invalidatePatientRequests,
  patientAuthRequest,
  setPatientBffEnabled,
} from "@/lib/patient-auth-client";
import { forgetPortalHandoff } from "@/lib/patient-portal-handoff";

export type PatientUser = {
  id: string;
  fullName: string;
  user_metadata: { full_name: string };
  email?: string;
  phone?: string;
};
export type PatientSession = {
  enabled: boolean;
  /** "phone_required": an old account came in by e-mail and must confirm a phone first. */
  state: "anonymous" | "locked" | "authenticated" | "phone_required";
  user?: PatientUser;
  pinConfigured?: boolean;
  unlockedUntil?: string;
};
type PatientAuth = {
  session: PatientSession;
  refresh: () => Promise<void>;
  accept: (session: PatientSession) => void;
  lock: () => Promise<void>;
  signOut: () => Promise<void>;
};
const Context = createContext<PatientAuth | null>(null);
const LOCK_WARNING_MS = 60_000;

export function PatientAuthProvider({
  children,
  legacy,
}: {
  children: ReactNode;
  legacy: ReactNode;
}) {
  const [session, setSession] = useState<PatientSession | null>(null);
  const sessionSnapshot = useRef<PatientSession | null>(null);
  const updateSession = useCallback((next: PatientSession | null) => {
    sessionSnapshot.current = next;
    setSession(next);
  }, []);
  const [error, setError] = useState(false);
  const sequence = useRef(0);
  const blockedAction = useRef<"lock" | "logout" | null>(null);
  const [pendingAction, setPendingAction] = useState<"lock" | "logout" | null>(null);
  const queryClient = useQueryClient();
  const channel = useRef<BroadcastChannel | null>(null);
  const clear = useCallback(() => {
    sequence.current += 1;
    invalidatePatientRequests();
    void queryClient.cancelQueries();
    queryClient.clear();
  }, [queryClient]);
  const refresh = useCallback(async () => {
    if (blockedAction.current) return;
    const current = sequence.current;
    try {
      const result = await patientAuthRequest<PatientSession>("/session");
      if (current !== sequence.current) return;
      setPatientBffEnabled(result.enabled);
      // Returning from WhatsApp must not abort an in-flight anonymous login or registration.
      // Only a successful confirmation of the same enabled, anonymous state is exempt.
      // Same for a locked browser (CPF + PIN or a code typed after coming back from WhatsApp).
      const unchangedSignedOut =
        result.enabled === true &&
        result.state !== "authenticated" &&
        sessionSnapshot.current?.enabled === true &&
        sessionSnapshot.current.state === result.state;
      if (result.state !== "authenticated" && !unchangedSignedOut) clear();
      updateSession(result);
      setError(false);
    } catch (failure) {
      if (current !== sequence.current) return;
      // No connection or a slow 3G answer when the patient comes back to the
      // tab is not a verdict about the session: keep the screen and any
      // request in flight; the server still checks every call. Only a known
      // session survives this way; the first check still shows "Tentar de novo".
      if (
        failure instanceof Error &&
        failure.message === "patient_auth_unavailable" &&
        sessionSnapshot.current?.enabled === true
      ) {
        setError(true);
        return;
      }
      clear();
      // A definitive 401 means this device's native session is unusable; a
      // retry can never succeed, so fall back to login (a new OTP rotates it).
      if (failure instanceof Error && failure.message === "authentication_required") {
        setPatientBffEnabled(true);
        updateSession({ enabled: true, state: "anonymous" });
        setError(false);
        return;
      }
      updateSession(sessionSnapshot.current?.enabled ? { enabled: true, state: "locked" } : null);
      setError(true);
    }
  }, [clear, updateSession]);
  const accept = useCallback(
    (next: PatientSession) => {
      clear();
      updateSession(next);
      setError(false);
    },
    [clear, updateSession],
  );
  const lock = useCallback(async () => {
    blockedAction.current = "lock";
    clear();
    updateSession({ enabled: true, state: "locked", pinConfigured: session?.pinConfigured });
    channel.current?.postMessage("locked");
    try {
      await patientAuthRequest("/lock", {});
      blockedAction.current = null;
      setPendingAction(null);
    } catch (failure) {
      setPendingAction("lock");
      throw failure;
    }
  }, [clear, session?.pinConfigured, updateSession]);
  const signOut = useCallback(async () => {
    blockedAction.current = "logout";
    // The site's pre-registration data never outlives the session that used it.
    forgetPortalHandoff();
    clear();
    updateSession({ enabled: true, state: "anonymous" });
    channel.current?.postMessage("logout");
    try {
      await patientAuthRequest("/logout", {});
      blockedAction.current = null;
      setPendingAction(null);
    } catch (failure) {
      setPendingAction("logout");
      throw failure;
    }
  }, [clear, updateSession]);
  useEffect(() => {
    void refresh();
  }, [refresh]);
  useEffect(() => {
    channel.current =
      typeof BroadcastChannel === "undefined"
        ? null
        : new BroadcastChannel("eva-patient-auth-state");
    if (channel.current)
      channel.current.onmessage = (event) => {
        if (event.data !== "locked" && event.data !== "logout") return;
        clear();
        updateSession({
          enabled: true,
          state: event.data === "logout" ? "anonymous" : "locked",
          pinConfigured: true,
        });
      };
    const expired = () => {
      clear();
      updateSession({ enabled: true, state: "locked", pinConfigured: true });
    };
    const focus = () => {
      void refresh();
    };
    window.addEventListener("eva-patient-session-expired", expired);
    window.addEventListener("focus", focus);
    return () => {
      channel.current?.close();
      window.removeEventListener("eva-patient-session-expired", expired);
      window.removeEventListener("focus", focus);
    };
  }, [clear, refresh, updateSession]);
  const [lockSoon, setLockSoon] = useState(false);
  useEffect(() => {
    setLockSoon(false);
    if (session?.state !== "authenticated" || !session.unlockedUntil) return;
    const remaining = Date.parse(session.unlockedUntil) - Date.now();
    const timer = window.setTimeout(
      () => {
        void lock().catch(() => undefined);
      },
      Math.max(0, remaining),
    );
    // One minute of warning, so a patient filling a form is not surprised
    // by the lock and knows the way back (CPF + PIN).
    const warning = window.setTimeout(
      () => setLockSoon(true),
      Math.max(0, remaining - LOCK_WARNING_MS),
    );
    return () => {
      window.clearTimeout(timer);
      window.clearTimeout(warning);
    };
  }, [lock, session?.state, session?.unlockedUntil]);
  if (session && !session.enabled) return <>{legacy}</>;
  if (!session)
    return (
      <PatientLoadingScreen
        action={
          error ? (
            <button type="button" onClick={() => void refresh()}>
              Tentar novamente
            </button>
          ) : undefined
        }
      >
        <p role="status">
          {error ? "Não foi possível conferir seu acesso." : "Conferindo seu acesso…"}
        </p>
      </PatientLoadingScreen>
    );
  return (
    <Context.Provider value={{ session, refresh, accept, lock, signOut }}>
      {pendingAction ? (
        <div className="p-5" role="alert">
          <p>
            A tela foi bloqueada, mas o servidor ainda não confirmou{" "}
            {pendingAction === "logout" ? "a saída" : "o bloqueio"}. Tente novamente antes de deixar
            este aparelho.
          </p>
          <button
            type="button"
            className="mt-2 min-h-11 font-semibold underline"
            onClick={() =>
              void (pendingAction === "logout" ? signOut() : lock()).catch(() => undefined)
            }
          >
            Confirmar novamente
          </button>
        </div>
      ) : (
        <>
          {error ? (
            <p className="m-0 bg-amber-50 px-4 py-2 text-sm text-amber-950" role="status">
              Sem conexão com o portal agora. Confira a internet; tentaremos de novo quando você
              voltar a esta tela.{" "}
              <button
                type="button"
                className="min-h-11 font-semibold underline"
                onClick={() => void refresh()}
              >
                Tentar agora
              </button>
            </p>
          ) : null}
          {lockSoon && session.state === "authenticated" ? (
            <p className="m-0 bg-sky-50 px-4 py-2 text-sm text-sky-950" role="status">
              Por segurança, o portal será bloqueado em 1 minuto. Para continuar depois, entre de
              novo com seu CPF e PIN; nada do que já foi salvo se perde.
            </p>
          ) : null}
          {children}
        </>
      )}
    </Context.Provider>
  );
}

export function usePatientAuth() {
  return useContext(Context);
}
export function usePatientCompatibleAuth() {
  const patient = usePatientAuth();
  const legacy = useAuth();
  return patient
    ? { user: patient.session.user ?? null, signOut: patient.signOut }
    : { user: legacy.user, signOut: legacy.signOut };
}
