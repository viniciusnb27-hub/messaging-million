// Regras puras da Edge Function staff-invite (acessos da equipe).
// Sem APIs do Deno, para rodar também nos testes.

export type StaffAction =
  | "list"
  | "invite"
  | "change-role"
  | "suspend"
  | "reactivate"
  | "revoke-invitation";

export const staffActions: readonly StaffAction[] = [
  "list",
  "invite",
  "change-role",
  "suspend",
  "reactivate",
  "revoke-invitation",
];

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const emailPattern = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const roleCodePattern = /^[A-Za-z][A-Za-z0-9_]{1,39}$/;
const slugPattern = /^[a-z0-9][a-z0-9-]{1,62}$/;

/** Erro com mensagem já pronta para a tela, sem detalhe interno. */
export class StaffAccessError extends Error {
  readonly status: number;

  constructor(message: string, status: number) {
    super(message);
    this.status = status;
  }
}

export function isStaffAction(value: unknown): value is StaffAction {
  return typeof value === "string" && (staffActions as readonly string[]).includes(value);
}

function invalid(message: string): StaffAccessError {
  return new StaffAccessError(message, 422);
}

export function tenantSlugField(body: Record<string, unknown>): string {
  const value = String(body.tenantSlug ?? "")
    .trim()
    .toLowerCase();
  if (!slugPattern.test(value)) throw invalid("Empresa não informada.");
  return value;
}

export function uuidField(body: Record<string, unknown>, field: string): string {
  const value = String(body[field] ?? "").trim();
  if (!uuidPattern.test(value)) throw invalid("Registro inválido.");
  return value.toLowerCase();
}

export function emailField(body: Record<string, unknown>): string {
  const value = String(body.email ?? "")
    .trim()
    .toLowerCase();
  if (value.length > 254 || !emailPattern.test(value)) throw invalid("Informe um e-mail válido.");
  return value;
}

export function roleCodeField(body: Record<string, unknown>): string {
  const value = String(body.roleCode ?? "").trim();
  if (!roleCodePattern.test(value)) throw invalid("Escolha o papel do acesso.");
  return value.toUpperCase();
}

export function optionalText(body: Record<string, unknown>, field: string, max: number): string {
  const raw = body[field];
  if (raw === undefined || raw === null) return "";
  if (typeof raw !== "string") throw invalid("Texto inválido.");
  const value = raw.replace(/\s+/g, " ").trim();
  if (value.length > max) throw invalid("Texto muito longo.");
  return value;
}

/**
 * Endereço para onde o link do e-mail leva (tela "Definir senha"). Vem só da
 * configuração do servidor, nunca do pedido, para o link não poder apontar para
 * outro site. Exige https (http só em localhost, para desenvolvimento).
 */
export function resolveRedirectUrl(configured: string | undefined): string {
  const raw = String(configured ?? "").trim();
  if (!raw) throw new StaffAccessError("Envio de convites não configurado.", 503);
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    throw new StaffAccessError("Envio de convites não configurado.", 503);
  }
  const local = url.hostname === "localhost" || url.hostname === "127.0.0.1";
  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
    throw new StaffAccessError("Envio de convites não configurado.", 503);
  }
  url.hash = "";
  url.search = "";
  return url.toString();
}

/**
 * O Auth recusou o convite porque o e-mail já tem conta CONFIRMADA (em qualquer
 * empresa). Para conta ainda não confirmada o GoTrue reenvia o convite sem erro.
 */
export function isExistingUserError(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;
  const { code, status, message } = error as {
    code?: unknown;
    status?: unknown;
    message?: unknown;
  };
  if (code === "email_exists" || code === "user_already_exists") return true;
  const text = typeof message === "string" ? message.toLowerCase() : "";
  return status === 422 && (text.includes("already") || text.includes("registered"));
}

/**
 * Resposta única do convite. Não diz se o e-mail já tinha conta (aqui ou em
 * outra empresa): o convite sempre fica pendente até a própria pessoa aceitar.
 */
export function inviteResult(email: string, roleCode: string) {
  return {
    email,
    roleCode,
    message:
      "Convite registrado. A pessoa vai receber um e-mail com o link para entrar e aceitar. Ela só aparece na equipe depois de aceitar.",
  };
}

/**
 * Link para quem já tem conta confirmada: entra pelo e-mail e aceita o convite
 * na tela de senha (modo=aceitar).
 */
export function acceptRedirectUrl(redirectTo: string): string {
  const url = new URL(redirectTo);
  url.searchParams.set("modo", "aceitar");
  return url.toString();
}

const knownMessages: Record<string, [string, number]> = {
  "staff_access:self_change": ["Você não pode alterar o seu próprio acesso.", 422],
  "staff_access:last_admin": [
    "A empresa precisa de pelo menos um administrador ativo. Promova outra pessoa antes.",
    422,
  ],
  "staff_access:membership_ended": ["Este acesso foi encerrado e não pode ser alterado.", 422],
  "staff_access:not_suspended": ["Só é possível religar um acesso desligado.", 422],
  "staff_access:already_member": [
    "Esta pessoa já faz parte da equipe. Para mudar o acesso, troque o papel na lista.",
    422,
  ],
  "staff_access:member_suspended": [
    "Esta pessoa está com o acesso desligado. Use “Religar acesso” na lista da equipe.",
    422,
  ],
  "staff_access:invite_ended": [
    "O acesso desta pessoa foi encerrado e não pode ser reaberto por convite.",
    422,
  ],
  "invitation already accepted": ["Este convite já foi usado.", 422],
};

/**
 * Traduz o erro do banco para mensagem genérica em português. Nunca repassa o
 * texto do Postgres (que poderia revelar estrutura ou dados).
 */
export function mapDatabaseError(error: unknown): StaffAccessError {
  const { code, message } = (error ?? {}) as { code?: unknown; message?: unknown };
  const text = typeof message === "string" ? message : "";
  const known = knownMessages[text];
  if (known) return new StaffAccessError(known[0], known[1]);
  switch (code) {
    case "42501":
      return new StaffAccessError(
        "Você não tem permissão para gerenciar acessos desta empresa.",
        403,
      );
    case "P0002":
      return new StaffAccessError("Registro não encontrado nesta empresa.", 404);
    case "22023":
    case "22P02":
      return new StaffAccessError("Dados inválidos. Confira e tente de novo.", 422);
    default:
      return new StaffAccessError("Não foi possível concluir a operação. Tente de novo.", 500);
  }
}

export interface RpcCall {
  functionName: string;
  input: Record<string, unknown>;
}

/** Monta a chamada ao banco de cada ação (exceto o envio do e-mail do convite). */
export function buildRpcCall(
  action: StaffAction,
  body: Record<string, unknown>,
  tenantSlug: string,
): RpcCall {
  switch (action) {
    case "list":
      return { functionName: "query_staff_access", input: { tenantSlug } };
    case "invite":
      return {
        functionName: "command_invite_staff",
        input: { tenantSlug, email: emailField(body), roleCode: roleCodeField(body) },
      };
    case "change-role":
      return {
        functionName: "command_change_staff_role",
        input: {
          tenantSlug,
          membershipId: uuidField(body, "membershipId"),
          roleCode: roleCodeField(body),
          reason: optionalText(body, "reason", 300),
        },
      };
    case "suspend":
    case "reactivate":
      return {
        functionName: "command_set_staff_access_status",
        input: {
          tenantSlug,
          membershipId: uuidField(body, "membershipId"),
          status: action === "suspend" ? "SUSPENDED" : "ACTIVE",
          reason: optionalText(body, "reason", 300),
        },
      };
    case "revoke-invitation":
      return {
        functionName: "command_revoke_organization_invitation",
        input: { invitationId: uuidField(body, "invitationId") },
      };
  }
}
