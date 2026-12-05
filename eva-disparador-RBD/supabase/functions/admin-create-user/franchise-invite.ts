// F50-U: input, decisions and messages of the franchise supervisor invite
// (admin-create-user, action "franchise-invite-seller"). Pure functions, no
// Deno or network: the edge and the unit tests import the same code.
//
// The database is the authority (flag, active supervisor of the unit,
// seller-only target in the same company). This file only shapes the input,
// never accepts a role or a password from the client, and keeps every refusal
// neutral so an e-mail of another company is never revealed.

export const FRANCHISE_INVITE_ACTION = "franchise-invite-seller";

export const FRANCHISE_NEUTRAL_MESSAGE =
  "Não foi possível cadastrar este e-mail aqui. Se a pessoa já usa a EVA, peça à Diretoria para incluí-la.";

export const FRANCHISE_ALREADY_MESSAGE = "Esta pessoa já está na equipe.";

// Same answer for a new e-mail (invite sent) and an unavailable one (other
// company, other role, internal Yatta seller): the supervisor never learns
// whether the e-mail already exists in the EVA.
export const FRANCHISE_SUBMITTED_MESSAGE =
  "Pedido registrado. Se este e-mail puder entrar na equipe, a pessoa recebe no e-mail o convite de primeiro acesso e cria a própria senha. Se ela já usa a EVA, peça à Diretoria para incluí-la.";

export type FranchiseContractType = "CLT" | "PJ" | "MEI";

export type FranchiseInviteInput = {
  empresaId: string;
  businessUnitId: string;
  name: string;
  email: string;
  phoneDigits: string;
  contractType: FranchiseContractType;
};

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const emailPattern = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

type Parsed =
  | { ok: true; value: FranchiseInviteInput }
  | { ok: false; status: number; error: string };

export function parseFranchiseInvite(body: Record<string, unknown>): Parsed {
  // The role is fixed: anything other than seller is refused, never mapped.
  if (body.role !== undefined && body.role !== "seller") {
    return { ok: false, status: 403, error: "A supervisora cadastra só vendedor." };
  }
  if (body.password !== undefined) {
    return { ok: false, status: 400, error: "A senha é criada pela própria pessoa no convite." };
  }
  const empresaId = typeof body.empresaId === "string" ? body.empresaId : "";
  const businessUnitId = typeof body.businessUnitId === "string" ? body.businessUnitId : "";
  const name = typeof body.name === "string" ? body.name.trim().replace(/\s+/g, " ") : "";
  const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
  let phoneDigits = typeof body.phone === "string" ? body.phone.replace(/\D/g, "") : "";
  if (phoneDigits.length === 13 && phoneDigits.startsWith("55")) phoneDigits = phoneDigits.slice(2);
  const contractType = typeof body.contractType === "string" ? body.contractType.toUpperCase() : "";
  if (
    !uuidPattern.test(empresaId) ||
    !uuidPattern.test(businessUnitId) ||
    name.length < 3 ||
    name.length > 120 ||
    !emailPattern.test(email) ||
    email.length > 254 ||
    !/^\d{11}$/.test(phoneDigits) ||
    !["CLT", "PJ", "MEI"].includes(contractType)
  ) {
    return {
      ok: false,
      status: 400,
      error: "Informe nome, e-mail, celular com DDD e tipo de contrato (CLT, PJ ou MEI).",
    };
  }
  return {
    ok: true,
    value: {
      empresaId,
      businessUnitId,
      name,
      email,
      phoneDigits,
      contractType: contractType as FranchiseContractType,
    },
  };
}

export type FranchiseInviteDecision =
  | { kind: "create" }
  | { kind: "link"; userId: string }
  | { kind: "already"; message: string }
  | { kind: "neutral"; message: string };

export function franchiseInviteDecision(plan: unknown): FranchiseInviteDecision {
  const value = (plan ?? {}) as { acao?: unknown; userId?: unknown };
  // "criar": e-mail without an account; the only case that may invite.
  if (value.acao === "criar") return { kind: "create" };
  if (
    value.acao === "vincular" &&
    typeof value.userId === "string" &&
    uuidPattern.test(value.userId)
  ) {
    return { kind: "link", userId: value.userId };
  }
  if (value.acao === "ja_na_equipe") return { kind: "already", message: FRANCHISE_ALREADY_MESSAGE };
  // "indisponivel" (or anything else): the supervisor gets the same answer as a
  // new invite, and nothing is sent, provisioned or deleted.
  return { kind: "neutral", message: FRANCHISE_SUBMITTED_MESSAGE };
}

const parseInstant = (value: unknown) => (typeof value === "string" ? Date.parse(value) : NaN);

/**
 * True only when the Auth user returned by the invite was created by THIS
 * request. For an existing unconfirmed account Supabase returns that account:
 * it must never be provisioned (profile/role overwritten) nor deleted.
 * All three must hold: created_at not before this request (reference time from
 * the database clock, see franchiseInviteReferenceMs), invited_at equal to
 * created_at (1 s slack: a fresh invite stamps both together; an old account
 * re-invited keeps the old created_at) and no sign-in ever (last_sign_in_at null).
 */
export function franchiseInviteCreatedNow(
  user:
    | { created_at?: unknown; invited_at?: unknown; last_sign_in_at?: unknown }
    | null
    | undefined,
  requestStartedAtMs: number,
  toleranceMs = 5_000,
  invitedSlackMs = 1_000,
): boolean {
  const createdAt = parseInstant(user?.created_at);
  const invitedAt = parseInstant(user?.invited_at);
  return (
    Number.isFinite(requestStartedAtMs) &&
    Number.isFinite(createdAt) &&
    createdAt >= requestStartedAtMs - toleranceMs &&
    Number.isFinite(invitedAt) &&
    Math.abs(invitedAt - createdAt) <= invitedSlackMs &&
    (user?.last_sign_in_at === null || user?.last_sign_in_at === undefined)
  );
}

/**
 * Reference time of the request, from the database clock (now() returned by
 * eva_franquia_supervisor_convite_preparar as dbNowMs), never the edge clock.
 * Null when missing: the edge then invites nobody.
 */
export function franchiseInviteReferenceMs(plan: unknown): number | null {
  const value = (plan ?? {}) as { dbNowMs?: unknown };
  const ms = typeof value.dbNowMs === "string" ? Number(value.dbNowMs) : value.dbNowMs;
  return typeof ms === "number" && Number.isFinite(ms) && ms > 0 ? ms : null;
}

/**
 * Server-side check, with the caller JWT, that the caller is the supervisor of
 * this unit (eva_franquia_meu_acesso). The Diretoria (clevel) does not use this
 * path. The database checks again in the service_role preparar.
 */
export function franchiseCallerIsUnitSupervisor(access: unknown, businessUnitId: string): boolean {
  const value = (access ?? {}) as { clevel?: unknown; unidades?: unknown };
  if (value.clevel === true || !Array.isArray(value.unidades)) return false;
  return value.unidades.some((item) => {
    const unit = (item ?? {}) as { businessUnitId?: unknown; papel?: unknown };
    return unit.businessUnitId === businessUnitId && unit.papel === "supervisor";
  });
}

const RPC_REFUSALS: Record<string, { status: number; error: string }> = {
  franquia_supervisor_cadastro_desligado: {
    status: 403,
    error: "O cadastro de vendedor pela supervisora ainda está desligado.",
  },
  franquia_sem_acesso: { status: 403, error: "Só a supervisora desta franquia pode cadastrar." },
  franquia_papel_nao_vendedor: { status: 403, error: "A supervisora cadastra só vendedor." },
  franquia_nao_encontrada: { status: 404, error: "Franquia não encontrada. Atualize a tela." },
  franquia_sem_equipe: {
    status: 409,
    error: "Esta franquia ainda não tem equipe. Fale com a Diretoria.",
  },
  franquia_cadastro_incompleto: {
    status: 400,
    error: "Informe nome, e-mail, celular com DDD e tipo de contrato (CLT, PJ ou MEI).",
  },
};

export function franchiseRpcRefusal(error: unknown): { status: number; error: string } {
  const message =
    error && typeof error === "object" && "message" in error
      ? String((error as { message: unknown }).message)
      : "";
  const code = Object.keys(RPC_REFUSALS).find((key) => message.includes(key));
  // Anything else (ineligible, other franchise) gets the neutral answer.
  return code ? RPC_REFUSALS[code] : { status: 409, error: FRANCHISE_NEUTRAL_MESSAGE };
}

/** First-access page of the existing invite flow, on an allowed browser origin only. */
export function franchiseInviteRedirect(allowedOrigin: string | undefined): string | null {
  if (!allowedOrigin) return null;
  let url: URL;
  try {
    url = new URL(allowedOrigin);
  } catch {
    return null;
  }
  const local = url.hostname === "localhost" || url.hostname === "127.0.0.1";
  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) return null;
  return `${url.origin}/reset-password`;
}
