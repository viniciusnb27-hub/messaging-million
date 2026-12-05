import { createClient } from "@supabase/supabase-js";
import { supabase } from "@/integrations/supabase/client";
import { isPatientBffEnabled, patientAuthRequest } from "@/lib/patient-auth-client";

export type PatientAccountSettingsErrorCode =
  | "SESSION"
  | "ACCOUNT_MISMATCH"
  | "REAUTH_REQUIRED"
  | "WEAK_PASSWORD"
  | "SAME_PASSWORD"
  | "RATE_LIMIT"
  | "INVALID_INPUT"
  | "UPDATE_FAILED";

export class PatientAccountSettingsError extends Error {
  constructor(readonly code: PatientAccountSettingsErrorCode) {
    const message: Record<PatientAccountSettingsErrorCode, string> = {
      SESSION: "Sua sessão expirou. Entre novamente para alterar os dados da conta.",
      ACCOUNT_MISMATCH: "A sessão não corresponde a esta conta. Entre novamente para continuar.",
      REAUTH_REQUIRED:
        "Saia e entre novamente para confirmar sua identidade. Depois, tente de novo.",
      WEAK_PASSWORD:
        "Escolha uma senha mais forte, com pelo menos 12 caracteres, e evite uma senha já usada.",
      SAME_PASSWORD: "A nova senha precisa ser diferente da senha atual.",
      RATE_LIMIT: "Muitas tentativas em pouco tempo. Aguarde alguns minutos e tente novamente.",
      INVALID_INPUT: "Confira os dados informados e tente novamente.",
      UPDATE_FAILED: "Não foi possível salvar esta alteração. Tente novamente.",
    };
    super(message[code]);
    this.name = "PatientAccountSettingsError";
  }
}

/** retentionNotice is the text for the patient; resolution is missing before the migration. */
export type PatientAccountDeletion = {
  requestId: string;
  status: "RECEIVED" | "ALREADY_OPEN";
  retentionNotice: string;
  resolution?: {
    state: "COMPLETED" | "PENDING_DEBT" | "PENDING_REVIEW";
    debt: { amountCents: number; projectedFineCents: number } | null;
    chargeDelivery: "WHATSAPP_QUEUED" | "NOT_SENT" | null;
  };
};

export async function requestPatientAccountDeletion() {
  const result = await patientAuthRequest<{ data: PatientAccountDeletion }>(
    "/account/delete-request",
    { confirmed: true },
  );
  return result.data;
}

function authErrorCode(error: unknown): string {
  if (!error || typeof error !== "object") return "";
  const candidate = error as { code?: unknown; status?: unknown; message?: unknown };
  return [candidate.code, candidate.status, candidate.message]
    .filter((value) => typeof value === "string" || typeof value === "number")
    .join(" ")
    .toLowerCase();
}

function mapUpdateError(error: unknown): PatientAccountSettingsError {
  const detail = authErrorCode(error);
  if (/session_not_found|jwt expired|token expired|401/.test(detail))
    return new PatientAccountSettingsError("SESSION");
  if (/reauth|recent login|recently authenticated/.test(detail))
    return new PatientAccountSettingsError("REAUTH_REQUIRED");
  if (/weak_password|password_too_short|password_strength/.test(detail))
    return new PatientAccountSettingsError("WEAK_PASSWORD");
  if (/same_password|password_not_changed/.test(detail))
    return new PatientAccountSettingsError("SAME_PASSWORD");
  if (/rate_limit|too_many_requests|over_request_rate_limit/.test(detail))
    return new PatientAccountSettingsError("RATE_LIMIT");
  return new PatientAccountSettingsError("UPDATE_FAILED");
}

async function getExpectedAuthUser(expectedUserId: string) {
  if (!expectedUserId.trim()) throw new PatientAccountSettingsError("ACCOUNT_MISMATCH");
  const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
  const session = sessionData.session;
  if (sessionError || !session?.access_token || !session.refresh_token)
    throw new PatientAccountSettingsError("SESSION");

  const { data, error } = await supabase.auth.getUser(session.access_token);
  if (error || !data.user) throw new PatientAccountSettingsError("SESSION");
  if (data.user.id !== expectedUserId) throw new PatientAccountSettingsError("ACCOUNT_MISMATCH");
  return { session, user: data.user };
}

export async function readPatientContactEmail(expectedUserId: string): Promise<string | null> {
  if (isPatientBffEnabled())
    return (
      (await patientAuthRequest<{ email: string }>("/profile", { action: "read" })).email || null
    );
  const { user } = await getExpectedAuthUser(expectedUserId);
  const value = user.user_metadata?.patient_contact_email;
  return typeof value === "string" ? value : null;
}

async function createAccountBoundAuth(expectedUserId: string) {
  const { session } = await getExpectedAuthUser(expectedUserId);

  const url = import.meta.env.VITE_SUPABASE_URL || import.meta.env.SUPABASE_URL;
  const key =
    import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY || import.meta.env.SUPABASE_PUBLISHABLE_KEY;
  if (!url || !key) throw new PatientAccountSettingsError("UPDATE_FAILED");

  const isolated = createClient(url, key, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  const { data: isolatedData, error: isolatedError } = await isolated.auth.setSession({
    access_token: session.access_token,
    refresh_token: session.refresh_token,
  });
  if (isolatedError || isolatedData.user?.id !== expectedUserId)
    throw new PatientAccountSettingsError("ACCOUNT_MISMATCH");
  return isolated.auth;
}

export async function updatePatientPassword(
  expectedUserId: string,
  newPassword: string,
): Promise<void> {
  if (isPatientBffEnabled()) throw new PatientAccountSettingsError("REAUTH_REQUIRED");
  if (newPassword.length < 12) throw new PatientAccountSettingsError("INVALID_INPUT");
  const auth = await createAccountBoundAuth(expectedUserId);
  const { data, error } = await auth.updateUser({ password: newPassword });
  if (error) throw mapUpdateError(error);
  if (data.user?.id !== expectedUserId) throw new PatientAccountSettingsError("ACCOUNT_MISMATCH");
}

export async function updatePatientContactEmail(
  expectedUserId: string,
  email: string,
): Promise<void> {
  if (isPatientBffEnabled()) {
    await patientAuthRequest("/profile", { email });
    return;
  }
  const contactEmail = email.trim();
  if (contactEmail && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(contactEmail))
    throw new PatientAccountSettingsError("INVALID_INPUT");
  const auth = await createAccountBoundAuth(expectedUserId);

  // Auth.email remains the login identity. Persist only this optional contact
  // key; Supabase merges user metadata and does not replace other profile data.
  const { data, error } = await auth.updateUser({
    data: { patient_contact_email: contactEmail || null },
  });
  if (error) throw mapUpdateError(error);
  if (data.user?.id !== expectedUserId) throw new PatientAccountSettingsError("ACCOUNT_MISMATCH");
}
