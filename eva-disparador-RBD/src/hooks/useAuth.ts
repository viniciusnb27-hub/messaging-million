import { useEffect } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { SUPABASE_REQUEST_TIMEOUT_MS } from "@/integrations/supabase/timeouts";
import { clearSelectedEmpresaId } from "@/lib/empresa-selection";
import { clearVenderLocalData } from "@/lib/eva/vender/local-data";
import { useAuthStore } from "@/stores/authStore";

let authInitialized = false;

/**
 * Teto do bootstrap = o mesmo do client (30s). `getSession()` inclui o refresh do
 * token vencido; liberar antes (era 8s) mandava o usuário ao login no reload pós-deploy.
 */
export const AUTH_BOOTSTRAP_TIMEOUT_MS = SUPABASE_REQUEST_TIMEOUT_MS;

export function AuthInitializer() {
  useEffect(() => {
    if (authInitialized) return;
    authInitialized = true;

    const store = useAuthStore.getState();
    const finishBootstrap = () => {
      if (!useAuthStore.getState().hasBootstrapped) {
        useAuthStore.setState({ loading: false, hasBootstrapped: true });
      }
    };

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange((_event, session) => {
      store.setSession(session);
      if (!useAuthStore.getState().hasBootstrapped) {
        useAuthStore.setState({ loading: false, hasBootstrapped: true });
      } else if (useAuthStore.getState().loading) {
        useAuthStore.setState({ loading: false });
      }
    });

    supabase.auth
      .getSession()
      .then(({ data: { session } }) => {
        store.setSession(session);
        finishBootstrap();
      })
      .catch(finishBootstrap);

    const bootstrapTimeout = window.setTimeout(finishBootstrap, AUTH_BOOTSTRAP_TIMEOUT_MS);

    return () => {
      subscription.unsubscribe();
      window.clearTimeout(bootstrapTimeout);
      authInitialized = false;
    };
  }, []);

  return null;
}

export function useAuth() {
  const queryClient = useQueryClient();
  const user = useAuthStore((state) => state.user);
  const session = useAuthStore((state) => state.session);
  const loading = useAuthStore((state) => state.loading);

  const signIn = async (identifier: string, password: string) => {
    const normalizedIdentifier = identifier.trim().toLowerCase();
    const documentOrPhoneDigits = normalizedIdentifier.replace(/\D/g, "");
    if (!normalizedIdentifier.includes("@") && !/^\d{10,15}$/.test(documentOrPhoneDigits)) {
      return {
        error: new Error("Informe CPF, CNPJ, celular ou e-mail cadastrado."),
        mfaRequired: false,
      };
    }

    const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
    const publishableKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY;
    if (!supabaseUrl || !publishableKey) {
      return { error: new Error("Autenticação indisponível."), mfaRequired: false };
    }

    try {
      const response = await fetch(
        `${supabaseUrl.replace(/\/$/, "")}/functions/v1/eva-auth-login`,
        {
          method: "POST",
          cache: "no-store",
          headers: {
            apikey: publishableKey,
            Authorization: `Bearer ${publishableKey}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({ identifier: normalizedIdentifier, password }),
        },
      );
      const payload = (await response.json().catch(() => null)) as {
        code?: string;
        error?: string;
        session?: { access_token?: string; refresh_token?: string };
      } | null;

      if (
        !response.ok ||
        typeof payload?.session?.access_token !== "string" ||
        typeof payload.session.refresh_token !== "string"
      ) {
        return {
          error: new Error(
            payload?.code === "PASSWORD_RESET_REQUIRED"
              ? "PASSWORD_RESET_REQUIRED"
              : payload?.error || "Credenciais invalidas.",
          ),
          mfaRequired: false,
        };
      }

      const { error } = await supabase.auth.setSession({
        access_token: payload.session.access_token,
        refresh_token: payload.session.refresh_token,
      });
      return { error, mfaRequired: false };
    } catch {
      return {
        error: new Error("Não foi possível acessar a autenticação. Tente novamente."),
        mfaRequired: false,
      };
    }
  };

  const signOut = async () => {
    const currentUserId = useAuthStore.getState().user?.id;
    let signOutError: unknown = null;
    try {
      const result = await supabase.auth.signOut();
      signOutError = result.error;
    } finally {
      clearVenderLocalData();
      await queryClient.cancelQueries();
      queryClient.clear();
    }
    if (signOutError) throw signOutError;
    useAuthStore.getState().setSession(null);
    clearSelectedEmpresaId(currentUserId);
  };

  const signUp = async () => ({
    error: new Error("Contas sao criadas pela administracao da EVA."),
  });

  /**
   * This is a deliberately neutral request. It does not reveal whether an
   * identifier belongs to a patient, create an Auth user, or send a message.
   * WhatsApp delivery remains a separate, explicitly controlled operation.
   */
  const requestPatientAccessLookup = async (identifier: string) => {
    const normalizedIdentifier = identifier.trim().toLowerCase();
    const digits = normalizedIdentifier.replace(/\D/g, "");
    if (!/^\d{10,15}$/.test(digits)) {
      return { error: new Error("Informe CPF ou celular cadastrado.") };
    }
    try {
      await supabase.functions.invoke("eva-patient-account-lookup", {
        body: { identifier: digits },
      });
    } catch {
      // Keep the result neutral: failures never reveal account availability.
    }
    return { error: null };
  };

  const resetPassword = async (email: string) => {
    const normalizedEmail = email.trim().toLowerCase();
    if (!normalizedEmail.includes("@")) return { error: new Error("Informe o e-mail cadastrado.") };
    return supabase.auth.resetPasswordForEmail(normalizedEmail, {
      redirectTo: `${window.location.origin}/reset-password`,
    });
  };

  /**
   * First access is deliberately server-authoritative. The browser never
   * creates an Auth user or decides whether the supplied phone/CPF is eligible;
   * the Edge Function remains the authority for the neutral outcome.
   */
  const requestFirstAccess = async (
    challenge: string,
    otp: string,
    cpf: string,
    password: string,
  ) => {
    const normalizedChallenge = challenge.trim();
    if (
      !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[A-Za-z0-9_-]{42,44}$/i.test(
        normalizedChallenge,
      )
    ) {
      return {
        error: new Error("Este link de primeiro acesso não é válido ou expirou."),
        completed: false,
      };
    }

    const normalizedOtp = otp.replace(/\D/g, "");
    const normalizedCpf = cpf.replace(/\D/g, "");
    if (!/^\d{6}$/.test(normalizedOtp))
      return {
        error: new Error("Informe o código de 6 dígitos recebido no WhatsApp."),
        completed: false,
      };
    if (!/^\d{11}$/.test(normalizedCpf))
      return { error: new Error("Informe um CPF válido com 11 dígitos."), completed: false };
    if (password.length < 12)
      return { error: new Error("A senha deve ter pelo menos 12 caracteres."), completed: false };
    try {
      const { data, error } = await supabase.functions.invoke("eva-patient-first-access-request", {
        // The server owns the post-recovery destination. Do not accept a
        // browser-controlled redirect target on a public first-access route.
        body: { challenge: normalizedChallenge, otp: normalizedOtp, cpf: normalizedCpf, password },
      });
      if (error)
        return {
          error: new Error("Não foi possível concluir o primeiro acesso."),
          completed: false,
        };
      return { error: null, completed: data?.completed === true };
    } catch {
      // Keep the client response indistinguishable from a successful request.
    }

    return { error: null, completed: false };
  };

  const requestPasswordRecovery = async (identifier: string) => {
    const digits = identifier.replace(/\D/g, "");
    if (!/^\d{10,15}$/.test(digits))
      return { error: new Error("Informe CPF ou celular cadastrado."), recoveryChallenge: null };
    try {
      const { data, error } = await supabase.functions.invoke("eva-patient-account-lookup", {
        body: { action: "password_recovery", identifier: digits },
      });
      if (error || !data || typeof data.recoveryChallenge !== "string")
        return {
          error: new Error("Não foi possível iniciar a recuperação."),
          recoveryChallenge: null,
        };
      return { error: null, recoveryChallenge: data.recoveryChallenge };
    } catch {
      return {
        error: new Error("Não foi possível iniciar a recuperação."),
        recoveryChallenge: null,
      };
    }
  };

  const completePasswordRecovery = async (
    recoveryChallenge: string,
    otp: string,
    password: string,
  ) => {
    const normalizedOtp = otp.replace(/\D/g, "");
    if (!/^\d{6}$/.test(normalizedOtp))
      return { error: new Error("Informe o código de 6 dígitos recebido no WhatsApp.") };
    if (password.length < 12)
      return { error: new Error("A senha deve ter pelo menos 12 caracteres.") };
    try {
      const { data, error } = await supabase.functions.invoke("eva-patient-password-recovery", {
        body: { recoveryChallenge, otp: normalizedOtp, password },
      });
      if (error || data?.completed !== true)
        return { error: new Error("Não foi possível concluir a recuperação.") };
      return { error: null };
    } catch {
      return { error: new Error("Não foi possível concluir a recuperação.") };
    }
  };

  return {
    user,
    session,
    loading,
    signIn,
    signUp,
    signOut,
    resetPassword,
    requestFirstAccess,
    requestPasswordRecovery,
    completePasswordRecovery,
    requestPatientAccessLookup,
  };
}
