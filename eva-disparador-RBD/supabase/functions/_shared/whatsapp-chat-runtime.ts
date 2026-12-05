// Dependências reais da máquina de estados do chat (whatsapp-chat-registration.ts).
// O PIN e a credencial nativa usam o MESMO pepper e a MESMA fórmula do BFF do portal
// (src/lib/patient-auth-crypto.ts e patient-auth-server.ts): EVA_PATIENT_AUTH_PEPPER
// precisa estar também no ambiente das Edges. Sem ele, o chat não cria nem confere PIN.
import { hmacSha256Hex as hmacHex, sha256Hex } from "./hash.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { configuredPatientOrigin } from "./patient-origin.ts";
import { logEvent } from "./request-security.ts";
import type { ChatDeps, ChatRpcResult, NativeSession } from "./whatsapp-chat-registration.ts";

type ServiceClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
  auth: {
    admin: {
      createUser(
        input: Record<string, unknown>,
      ): Promise<{ data: { user: { id: string } | null }; error: unknown }>;
      updateUserById(
        id: string,
        input: Record<string, unknown>,
      ): Promise<{ data: unknown; error: unknown }>;
    };
  };
};

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** Same as patientAuthDigest in src/lib/patient-auth-crypto.ts. */
export async function patientAuthDigest(
  pepper: string,
  purpose: string,
  value: string,
): Promise<string> {
  if (pepper.length < 32) throw new Error("patient_auth_configuration");
  return hmacHex(pepper, `eva:patient-auth:v1:${purpose}:${value}`);
}

function rpcError(error: unknown): ChatRpcResult["error"] {
  if (!error) return null;
  const value = error as { code?: unknown; message?: unknown };
  return {
    code: typeof value.code === "string" ? value.code : undefined,
    message: typeof value.message === "string" ? value.message : undefined,
  };
}

function sessionIdFromToken(token: string): string | null {
  try {
    const encoded = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const claims = JSON.parse(atob(encoded.padEnd(Math.ceil(encoded.length / 4) * 4, "=")));
    return typeof claims?.session_id === "string" ? claims.session_id : null;
  } catch {
    return null;
  }
}

export function createWhatsAppChatDeps(service: ServiceClient): ChatDeps {
  const env = (name: string) => Deno.env.get(name)?.trim() ?? "";
  const pepper = env("EVA_PATIENT_AUTH_PEPPER");
  const supabaseUrl = env("SUPABASE_URL").replace(/\/+$/, "");
  const anonKey = env("SUPABASE_ANON_KEY");
  const origin = configuredPatientOrigin();
  const digest = (purpose: string, value: string) => patientAuthDigest(pepper, purpose, value);
  const nativeCredential = async (userId: string, version: number) =>
    `Eva#1${await digest("native-credential", `${userId}:${version}`)}`;
  const portalHeaders = (accessToken: string, proof: string) => ({
    Authorization: `Bearer ${accessToken}`,
    apikey: anonKey,
    "x-eva-patient-proof": proof,
    "Content-Type": "application/json",
  });

  return {
    rpc: async (fn, args) => {
      try {
        const { data, error } = await service.rpc(fn, args);
        return { data, error: rpcError(error) };
      } catch {
        // A thrown transport error ends this chat turn; the normal flow answers instead.
        return { data: null, error: { code: "exception" } };
      }
    },
    pinSecret: async (pin) => (pepper.length >= 32 ? await digest("account-pin", pin) : null),
    createPatientUser: async ({ phone, fullName, challengeId, sessionId }) => {
      const { data, error } = await service.auth.admin.createUser({
        phone,
        // The WhatsApp conversation is the proof of this phone (the portal's code also
        // arrives by WhatsApp); the Auth hook accepts only the VERIFIED challenge.
        phone_confirm: true,
        user_metadata: { full_name: fullName },
        app_metadata: {
          eva_patient_self_registration_challenge_id: challengeId,
          eva_patient_native_registration: true,
          eva_whatsapp_chat_session_id: sessionId,
        },
      });
      return !error && typeof data?.user?.id === "string" ? data.user.id : null;
    },
    rebindPatientUser: async ({ userId, challengeId, sessionId }) => {
      const { error } = await service.auth.admin.updateUserById(userId, {
        app_metadata: {
          eva_patient_self_registration_challenge_id: challengeId,
          eva_patient_native_registration: true,
          eva_whatsapp_chat_session_id: sessionId,
        },
      });
      return !error;
    },
    setNativeCredential: async (userId, version) => {
      if (pepper.length < 32) return false;
      const { error } = await service.auth.admin.updateUserById(userId, {
        password: await nativeCredential(userId, version),
      });
      return !error;
    },
    signInNative: async ({ phone, userId, version }): Promise<NativeSession | null> => {
      if (pepper.length < 32 || !supabaseUrl || !anonKey) return null;
      const client = createClient(supabaseUrl, anonKey, {
        auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
      });
      const { data, error } = await client.auth.signInWithPassword({
        phone,
        password: await nativeCredential(userId, version),
      });
      const accessToken = data?.session?.access_token ?? "";
      const sessionId = accessToken ? sessionIdFromToken(accessToken) : null;
      if (error || data?.user?.id !== userId || !sessionId) {
        if (data?.session) await client.auth.signOut({ scope: "local" }).catch(() => undefined);
        return null;
      }
      return {
        accessToken,
        sessionId,
        // "local" ends only this session on the server; the patient's portal sessions stay.
        signOut: async () => {
          await client.auth.signOut({ scope: "local" });
        },
      };
    },
    callPortalEdge: async (fn, body, auth) => {
      const response = await fetch(`${supabaseUrl}/functions/v1/${fn}`, {
        method: "POST",
        headers: portalHeaders(auth.accessToken, auth.proof),
        body: JSON.stringify(body),
        redirect: "error",
        signal: AbortSignal.timeout(45_000),
      });
      const parsed = await response.json().catch(() => null);
      return { status: response.status, body: parsed };
    },
    callPortalRpc: async (fn, args, auth) => {
      const response = await fetch(`${supabaseUrl}/rest/v1/rpc/${fn}`, {
        method: "POST",
        headers: portalHeaders(auth.accessToken, auth.proof),
        body: JSON.stringify(args),
        redirect: "error",
        signal: AbortSignal.timeout(20_000),
      });
      const parsed = await response.json().catch(() => null);
      return response.ok
        ? { data: parsed, error: null }
        : { data: null, error: rpcError(parsed) ?? { code: `http_${response.status}` } };
    },
    sha256Hex: (value) => sha256Hex(value),
    randomHex: (bytes) => toHex(crypto.getRandomValues(new Uint8Array(bytes))),
    links: { terms: `${origin}/termos`, privacy: `${origin}/privacidade`, portal: origin },
    log: (event, context = {}) => logEvent(event, context),
  };
}
