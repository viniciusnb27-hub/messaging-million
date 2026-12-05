import { useQuery } from "@tanstack/react-query";
import { gestorFunction } from "./edge-functions";
import { supabase } from "./supabase";
import { env } from "./env";

/**
 * Acessos da equipe (frente L34): convite, troca de papel, desligar/religar e
 * criação/troca de senha. A escrita passa pela Edge Function `staff-invite`,
 * que chama os comandos do banco com o JWT do usuário (permissão admin.full
 * conferida no banco). No modo demonstração tudo fica só na memória da aba.
 */

export type StaffMemberStatus = "ACTIVE" | "INVITED" | "SUSPENDED" | "ENDED";

export interface StaffRole {
  code: string;
  name: string;
  isAdmin: boolean;
}

export interface StaffMember {
  membershipId: string;
  profileId: string;
  fullName: string;
  email: string | null;
  status: StaffMemberStatus;
  joinedAt: string | null;
  isSelf: boolean;
  roles: StaffRole[];
}

export interface StaffInvitation {
  invitationId: string;
  email: string;
  roleCode: string;
  roleName: string;
  expiresAt: string;
  createdAt: string;
  expired: boolean;
}

export interface StaffAccessSnapshot {
  members: StaffMember[];
  invitations: StaffInvitation[];
  roles: StaffRole[];
}

export type StaffAction =
  "list" | "invite" | "change-role" | "suspend" | "reactivate" | "revoke-invitation";

export const STAFF_FUNCTION = gestorFunction("staff-invite");
export const SET_PASSWORD_PATH = "/definir-senha";
export const MIN_PASSWORD_LENGTH = 8;

// ---------------------------------------------------------------------------
// Rótulos e validação
// ---------------------------------------------------------------------------

export const staffStatusLabels: Record<StaffMemberStatus, string> = {
  ACTIVE: "Ativo",
  INVITED: "Convidado",
  SUSPENDED: "Desligado",
  ENDED: "Encerrado",
};

export function staffStatusTone(
  status: StaffMemberStatus,
): "success" | "warning" | "danger" | "neutral" {
  if (status === "ACTIVE") return "success";
  if (status === "INVITED") return "warning";
  if (status === "SUSPENDED") return "danger";
  return "neutral";
}

const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export function normalizeEmail(value: string): string {
  return value.trim().toLowerCase();
}

export function validateEmail(value: string): string | undefined {
  const email = normalizeEmail(value);
  if (!email) return "Informe o e-mail.";
  if (email.length > 254 || !emailPattern.test(email)) return "Informe um e-mail válido.";
  return undefined;
}

export interface InviteForm {
  fullName: string;
  email: string;
  roleCode: string;
}

export type InviteErrors = Partial<Record<keyof InviteForm, string>>;

export function validateInvite(form: InviteForm, roles: readonly StaffRole[]): InviteErrors {
  const errors: InviteErrors = {};
  const name = form.fullName.trim();
  if (name.length > 0 && name.length < 3) errors.fullName = "Informe o nome completo.";
  if (name.length > 120) errors.fullName = "Nome muito longo.";
  const emailError = validateEmail(form.email);
  if (emailError) errors.email = emailError;
  if (!roles.some((role) => role.code === form.roleCode)) errors.roleCode = "Escolha o papel.";
  return errors;
}

/** Regras da senha nova. Retorna a primeira falha, em português. */
export function validateNewPassword(
  password: string,
  confirmation: string,
  email?: string | null,
): string | undefined {
  if (password.length < MIN_PASSWORD_LENGTH) {
    return `A senha precisa ter pelo menos ${MIN_PASSWORD_LENGTH} caracteres.`;
  }
  if (password.length > 72) return "A senha pode ter no máximo 72 caracteres.";
  if (!/[A-Za-zÀ-ÿ]/.test(password) || !/\d/.test(password)) {
    return "Use letras e números na senha.";
  }
  if (/^\s|\s$/.test(password)) return "A senha não pode começar nem terminar com espaço.";
  const local = (email ?? "").split("@")[0]?.toLowerCase() ?? "";
  if (local.length >= 4 && password.toLowerCase().includes(local)) {
    return "A senha não pode conter o seu e-mail.";
  }
  if (password !== confirmation) return "As duas senhas não são iguais.";
  return undefined;
}

/** Papel principal (o primeiro) para a lista. */
export function primaryRole(member: Pick<StaffMember, "roles">): StaffRole | undefined {
  return member.roles[0];
}

/** Ações permitidas na linha do membro, espelhando as travas do banco. */
export function memberActions(member: StaffMember, snapshot: StaffAccessSnapshot) {
  const activeAdmins = snapshot.members.filter(
    (item) => item.status === "ACTIVE" && item.roles.some((role) => role.isAdmin),
  ).length;
  const isAdmin = member.roles.some((role) => role.isAdmin);
  const lastAdmin = isAdmin && member.status === "ACTIVE" && activeAdmins <= 1;
  const editable = !member.isSelf && member.status !== "ENDED";
  return {
    canChangeRole: editable,
    canSuspend: editable && member.status === "ACTIVE" && !lastAdmin,
    canReactivate: editable && member.status === "SUSPENDED",
    lastAdmin,
  };
}

// ---------------------------------------------------------------------------
// Link do e-mail (convite ou troca de senha)
// ---------------------------------------------------------------------------

export interface AuthRedirectInfo {
  type: "invite" | "recovery" | "signup" | "magiclink" | null;
  error: string | null;
}

/**
 * Lê o que o Supabase Auth devolve no endereço do link (#type=invite,
 * #error_code=otp_expired, ?code=...). Só interpreta; quem cria a sessão é o
 * cliente do Supabase (detectSessionInUrl).
 */
export function parseAuthRedirect(hash: string, search: string): AuthRedirectInfo {
  const params = new URLSearchParams(hash.replace(/^#/, ""));
  const query = new URLSearchParams(search.replace(/^\?/, ""));
  const read = (key: string) => params.get(key) ?? query.get(key);
  const rawType = read("type");
  const type =
    rawType === "invite" ||
    rawType === "recovery" ||
    rawType === "signup" ||
    rawType === "magiclink"
      ? rawType
      : null;
  const errorCode = read("error_code") ?? read("error");
  let error: string | null = null;
  if (errorCode) {
    error =
      errorCode === "otp_expired" || errorCode === "access_denied"
        ? "Este link expirou ou já foi usado. Peça um novo link abaixo."
        : "Não foi possível validar o link. Peça um novo link abaixo.";
  }
  return { type, error };
}

/** Como o Supabase Auth registra no JWT (amr) uma entrada pelo link do e-mail. */
const emailLinkMethods = new Set(["recovery", "invite", "magiclink", "otp", "email/signup"]);
/** Por quanto tempo depois de abrir o link a senha pode ser trocada sem a atual. */
export const EMAIL_LINK_WINDOW_MS = 60 * 60_000;

/**
 * Diz se a sessão foi aberta há pouco por um link do e-mail (convite, troca de
 * senha ou entrada por link). Lê o "amr" do token, que o servidor assina: um
 * "#type=recovery" colado no endereço não serve. Sessão aberta com senha, ou
 * antiga, não troca a senha sem um link novo.
 */
export function sessionFromEmailLink(
  accessToken: string | null | undefined,
  now: number = Date.now(),
): boolean {
  const payload = accessToken?.split(".")[1];
  if (!payload) return false;
  try {
    const base64 = payload.replace(/-/g, "+").replace(/_/g, "/");
    const padded = base64 + "=".repeat((4 - (base64.length % 4)) % 4);
    const claims = JSON.parse(atob(padded)) as { amr?: unknown };
    if (!Array.isArray(claims.amr)) return false;
    return claims.amr.some((entry: unknown) => {
      const { method, timestamp } = (entry ?? {}) as { method?: unknown; timestamp?: unknown };
      return (
        typeof method === "string" &&
        emailLinkMethods.has(method) &&
        typeof timestamp === "number" &&
        now - timestamp * 1000 <= EMAIL_LINK_WINDOW_MS &&
        timestamp * 1000 <= now + 60_000
      );
    });
  } catch {
    return false;
  }
}

export function setPasswordRedirectUrl(origin: string): string {
  return `${origin.replace(/\/+$/, "")}${SET_PASSWORD_PATH}`;
}

/** Mensagem genérica: não revela se o e-mail tem conta. */
export const RESET_REQUEST_MESSAGE =
  "Se este e-mail tiver acesso, você vai receber em instantes um link para criar uma senha nova. Confira também a caixa de spam.";

export async function requestPasswordReset(email: string, origin: string): Promise<void> {
  if (env.useMocks) return;
  const { error } = await supabase.auth.resetPasswordForEmail(normalizeEmail(email), {
    redirectTo: setPasswordRedirectUrl(origin),
  });
  // Limite de envios é o único erro mostrado; o resto vira a mensagem genérica.
  if (error && error.status === 429) {
    throw new Error("Muitos pedidos seguidos. Aguarde alguns minutos e tente de novo.");
  }
}

export async function updateOwnPassword(password: string): Promise<void> {
  if (env.useMocks) return;
  const { error } = await supabase.auth.updateUser({ password });
  if (!error) return;
  const code = (error as { code?: string }).code;
  if (code === "same_password") throw new Error("A senha nova precisa ser diferente da atual.");
  if (code === "weak_password")
    throw new Error("Senha fraca. Use mais caracteres, letras e números.");
  if (error.status === 401 || code === "session_not_found" || code === "session_expired") {
    throw new Error("O link expirou. Peça um novo link para criar a senha.");
  }
  throw new Error("Não foi possível salvar a senha. Tente de novo.");
}

// ---------------------------------------------------------------------------
// Chamadas ao servidor
// ---------------------------------------------------------------------------

async function functionErrorMessage(error: unknown): Promise<Error> {
  const context = (error as { context?: unknown } | null)?.context;
  if (context instanceof Response) {
    try {
      const body = (await context.clone().json()) as { error?: { message?: unknown } };
      const message = body.error?.message;
      if (typeof message === "string" && message) return new Error(message);
    } catch {
      // Resposta sem JSON: cai para a mensagem padrão.
    }
  }
  return new Error("Não foi possível concluir a operação. Tente de novo.");
}

export async function invokeStaffAccess<T>(
  action: StaffAction,
  tenantSlug: string,
  payload: Record<string, unknown> = {},
): Promise<T> {
  if (env.useMocks) return demoStaffAccess(action, payload) as T;
  const response = await supabase.functions.invoke(STAFF_FUNCTION, {
    body: { action, tenantSlug, ...payload },
  });
  if (response.error) throw await functionErrorMessage(response.error);
  return (response.data as { result: T }).result;
}

function text(value: unknown, fallback: string): string {
  if (typeof value === "string") return value;
  if (typeof value === "number") return String(value);
  return fallback;
}

function mapRole(raw: Record<string, unknown>): StaffRole {
  return {
    code: text(raw.code, ""),
    name: text(raw.name, ""),
    isAdmin: Boolean(raw.isAdmin),
  };
}

export function mapSnapshot(raw: unknown): StaffAccessSnapshot {
  const data = (raw ?? {}) as Record<string, unknown>;
  const list = (value: unknown) =>
    Array.isArray(value) ? (value as Record<string, unknown>[]) : [];
  return {
    members: list(data.members).map((member) => ({
      membershipId: text(member.membershipId, ""),
      profileId: text(member.profileId, ""),
      fullName: text(member.fullName, text(member.email, "Sem nome")),
      email: typeof member.email === "string" ? member.email : null,
      status: (["ACTIVE", "INVITED", "SUSPENDED", "ENDED"].includes(text(member.status, ""))
        ? member.status
        : "ENDED") as StaffMemberStatus,
      joinedAt: typeof member.joinedAt === "string" ? member.joinedAt : null,
      isSelf: Boolean(member.isSelf),
      roles: list(member.roles).map(mapRole),
    })),
    invitations: list(data.invitations).map((invitation) => ({
      invitationId: text(invitation.invitationId, ""),
      email: text(invitation.email, ""),
      roleCode: text(invitation.roleCode, ""),
      roleName: text(invitation.roleName, text(invitation.roleCode, "")),
      expiresAt: text(invitation.expiresAt, ""),
      createdAt: text(invitation.createdAt, ""),
      expired: Boolean(invitation.expired),
    })),
    roles: list(data.roles).map(mapRole),
  };
}

export async function loadStaffAccess(tenantSlug: string): Promise<StaffAccessSnapshot> {
  return mapSnapshot(await invokeStaffAccess<unknown>("list", tenantSlug));
}

export async function canManageStaffAccess(tenantSlug: string): Promise<boolean> {
  if (env.useMocks) return true;
  const response: { data: unknown; error: unknown } = await supabase.rpc(
    "query_can_manage_staff_access",
    { input: { tenantSlug } },
  );
  if (response.error) return false;
  return response.data === true;
}

/** Diz se o usuário logado é administrador da empresa (para menu e tela). */
export function useCanManageStaffAccess(tenantSlug: string, userId: string | null | undefined) {
  const query = useQuery({
    queryKey: ["staff-access", "can-manage", tenantSlug, userId ?? ""],
    queryFn: () => canManageStaffAccess(tenantSlug),
    enabled: env.useMocks || Boolean(userId),
    staleTime: 5 * 60_000,
  });
  return { canManage: query.data === true, loading: query.isLoading };
}

// ---------------------------------------------------------------------------
// Aceite do convite pelo próprio convidado (conta que já existia)
// ---------------------------------------------------------------------------

export interface MyStaffInvitation {
  invitationId: string;
  organizationName: string;
  roleName: string;
  expiresAt: string;
}

export const ACCEPT_MODE = "aceitar";

function acceptErrorMessage(error: unknown): Error {
  const { code, message } = (error ?? {}) as { code?: unknown; message?: unknown };
  if (message === "invitation already accepted") return new Error("Este convite já foi usado.");
  if (message === "staff_access:invitation_expired") {
    return new Error("Este convite venceu ou foi cancelado. Peça um novo ao administrador.");
  }
  if (message === "staff_access:member_inactive") {
    return new Error("Seu acesso a esta empresa está desligado. Fale com o administrador.");
  }
  if (code === "P0002") return new Error("Convite não encontrado para o seu e-mail.");
  return new Error("Não foi possível aceitar o convite. Tente de novo.");
}

export async function loadMyStaffInvitations(): Promise<MyStaffInvitation[]> {
  if (env.useMocks) return demoMyInvitations.map((item) => ({ ...item }));
  const response: { data: unknown; error: unknown } = await supabase.rpc(
    "query_my_staff_invitations",
  );
  if (response.error) throw new Error("Não foi possível carregar os seus convites.");
  const list = Array.isArray(response.data) ? (response.data as Record<string, unknown>[]) : [];
  return list.map((item) => ({
    invitationId: text(item.invitationId, ""),
    organizationName: text(item.organizationName, "Empresa"),
    roleName: text(item.roleName, ""),
    expiresAt: text(item.expiresAt, ""),
  }));
}

export async function acceptStaffInvitation(invitationId: string): Promise<void> {
  if (env.useMocks) {
    demoMyInvitations = demoMyInvitations.filter((item) => item.invitationId !== invitationId);
    return;
  }
  const response: { error: unknown } = await supabase.rpc("command_accept_staff_invitation", {
    input: { invitationId },
  });
  if (response.error) throw acceptErrorMessage(response.error);
}

// ---------------------------------------------------------------------------
// Demonstração (dados fictícios, só na memória)
// ---------------------------------------------------------------------------

const initialDemoMyInvitations: MyStaffInvitation[] = [
  {
    invitationId: "00000000-0000-4000-8000-00000000e001",
    organizationName: "Empresa Demonstração",
    roleName: "Vendedor",
    expiresAt: "2026-12-31T12:00:00.000Z",
  },
];
let demoMyInvitations = initialDemoMyInvitations.map((item) => ({ ...item }));

const demoRoles: StaffRole[] = [
  { code: "OWNER", name: "Administrador", isAdmin: true },
  { code: "MANAGER", name: "Gestor", isAdmin: false },
  { code: "SELLER", name: "Vendedor", isAdmin: false },
];

function initialDemoSnapshot(): StaffAccessSnapshot {
  return {
    roles: demoRoles,
    members: [
      {
        membershipId: "00000000-0000-4000-8000-00000000d001",
        profileId: "00000000-0000-4000-8000-000000000999",
        fullName: "Administrador Demo",
        email: "demo@yatta.com.br",
        status: "ACTIVE",
        joinedAt: "2026-09-01T12:00:00.000Z",
        isSelf: true,
        roles: [demoRoles[0]],
      },
      {
        membershipId: "00000000-0000-4000-8000-00000000d002",
        profileId: "00000000-0000-4000-8000-00000000d102",
        fullName: "Ana Exemplo",
        email: "ana.exemplo@example.com",
        status: "ACTIVE",
        joinedAt: "2026-09-10T12:00:00.000Z",
        isSelf: false,
        roles: [demoRoles[2]],
      },
      {
        membershipId: "00000000-0000-4000-8000-00000000d003",
        profileId: "00000000-0000-4000-8000-00000000d103",
        fullName: "Bruno Ficticio",
        email: "bruno.ficticio@example.com",
        status: "SUSPENDED",
        joinedAt: "2026-09-12T12:00:00.000Z",
        isSelf: false,
        roles: [demoRoles[1]],
      },
    ],
    invitations: [],
  };
}

let demoSnapshot = initialDemoSnapshot();

export function resetDemoStaffAccess() {
  demoSnapshot = initialDemoSnapshot();
  demoMyInvitations = initialDemoMyInvitations.map((item) => ({ ...item }));
}

function cloneSnapshot(): StaffAccessSnapshot {
  return JSON.parse(JSON.stringify(demoSnapshot)) as StaffAccessSnapshot;
}

function demoStaffAccess(action: StaffAction, payload: Record<string, unknown>): unknown {
  const findMember = () => {
    const member = demoSnapshot.members.find((item) => item.membershipId === payload.membershipId);
    if (!member) throw new Error("Registro não encontrado nesta empresa.");
    if (member.isSelf) throw new Error("Você não pode alterar o seu próprio acesso.");
    return member;
  };
  switch (action) {
    case "list":
      return cloneSnapshot();
    case "invite": {
      const email = normalizeEmail(text(payload.email, ""));
      const role = demoRoles.find((item) => item.code === payload.roleCode);
      if (validateEmail(email) || !role)
        throw new Error("Dados inválidos. Confira e tente de novo.");
      const existing = demoSnapshot.members.find((item) => item.email === email);
      if (existing?.status === "SUSPENDED") {
        throw new Error(
          "Esta pessoa está com o acesso desligado. Use “Religar acesso” na lista da equipe.",
        );
      }
      if (existing) {
        throw new Error(
          "Esta pessoa já faz parte da equipe. Para mudar o acesso, troque o papel na lista.",
        );
      }
      demoSnapshot.invitations = [
        {
          invitationId: `00000000-0000-4000-8000-${String(Date.now()).slice(-12).padStart(12, "0")}`,
          email,
          roleCode: role.code,
          roleName: role.name,
          createdAt: new Date().toISOString(),
          expiresAt: new Date(Date.now() + 7 * 86_400_000).toISOString(),
          expired: false,
        },
        ...demoSnapshot.invitations.filter((item) => item.email !== email),
      ];
      return {
        email,
        roleCode: role.code,
        message: "Convite registrado só nesta demonstração. Nenhum e-mail foi enviado.",
      };
    }
    case "change-role": {
      const member = findMember();
      const role = demoRoles.find((item) => item.code === payload.roleCode);
      if (!role) throw new Error("Dados inválidos. Confira e tente de novo.");
      member.roles = [role];
      return { membershipId: member.membershipId, roleCode: role.code, status: member.status };
    }
    case "suspend":
    case "reactivate": {
      const member = findMember();
      member.status = action === "suspend" ? "SUSPENDED" : "ACTIVE";
      return { membershipId: member.membershipId, status: member.status, changed: true };
    }
    case "revoke-invitation": {
      demoSnapshot.invitations = demoSnapshot.invitations.filter(
        (item) => item.invitationId !== payload.invitationId,
      );
      return { invitationId: payload.invitationId };
    }
  }
}
