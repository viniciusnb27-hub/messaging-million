// Verificacao do assertion SSO da EVA e sessao do Academy. Sem imports de servidor
// do Next, para rodar igual no app e no vitest. O Edge `academy-sso-handoff`
// assina com o mesmo segredo (EVA_SSO_SIGNING_SECRET, >= 32 bytes).
import { createHmac, randomUUID, timingSafeEqual } from "node:crypto";
import { z } from "zod";

export const evaRoles = ["seller", "supervisor", "sales_manager", "franchise_manager", "c_level", "admin"] as const;
export type EvaRole = (typeof evaRoles)[number];

export const assertionClaimsSchema = z.object({
  iss: z.literal("eva"),
  aud: z.literal("academy"),
  sub: z.string().min(1),
  jti: z.string().min(1),
  iat: z.number().int(),
  exp: z.number().int(),
  email: z.string().email(),
  name: z.string().min(1),
  role: z.enum(evaRoles),
});
export type AssertionClaims = z.infer<typeof assertionClaimsSchema>;

const sessionClaimsSchema = assertionClaimsSchema.extend({ aud: z.literal("academy-session") });
export type SessionClaims = z.infer<typeof sessionClaimsSchema>;

export const SESSION_TTL_SECONDS = 12 * 60 * 60;
const MAX_ASSERTION_TTL_SECONDS = 120;
const CLOCK_SKEW_SECONDS = 30;

export class SsoError extends Error {
  constructor(message = "Assertion invalida.") {
    super(message);
    this.name = "SsoError";
  }
}

function secret() {
  const value = process.env.EVA_SSO_SIGNING_SECRET?.trim();
  if (!value || Buffer.byteLength(value, "utf8") < 32) throw new SsoError("SSO EVA indisponivel.");
  return value;
}

function sign(input: string, key: string) {
  return createHmac("sha256", key).update(input, "utf8").digest("base64url");
}

function verifyToken<T extends { exp: number; iat: number }>(
  token: string,
  schema: z.ZodType<T>,
  nowSeconds: number,
  key = secret(),
): T {
  const parts = token.split(".");
  if (parts.length !== 3) throw new SsoError();
  const [header, payload, signature] = parts;
  const expected = Buffer.from(sign(`${header}.${payload}`, key));
  const received = Buffer.from(signature);
  if (expected.length !== received.length || !timingSafeEqual(expected, received)) throw new SsoError();
  let parsedHeader: { alg?: string };
  let claims: T;
  try {
    parsedHeader = JSON.parse(Buffer.from(header, "base64url").toString("utf8"));
    claims = schema.parse(JSON.parse(Buffer.from(payload, "base64url").toString("utf8")));
  } catch {
    throw new SsoError();
  }
  if (parsedHeader.alg !== "HS256") throw new SsoError();
  if (claims.exp <= nowSeconds || claims.iat > nowSeconds + CLOCK_SKEW_SECONDS) throw new SsoError("Assertion expirada.");
  return claims;
}

// Uso unico do jti. Memoria do processo: o app roda em uma instancia so; se escalar
// para varias, mover para o banco. O TTL de 60 s limita a janela de qualquer jeito.
const usedJti = new Map<string, number>();

function consumeJti(jti: string, expSeconds: number, nowSeconds: number) {
  for (const [id, exp] of usedJti) if (exp <= nowSeconds) usedJti.delete(id);
  if (usedJti.has(jti)) throw new SsoError("Assertion ja utilizada.");
  usedJti.set(jti, expSeconds);
}

export function resetUsedJtiForTests() {
  usedJti.clear();
}

export function verifyAssertion(assertion: string, nowSeconds = Math.floor(Date.now() / 1000)): AssertionClaims {
  const claims = verifyToken(assertion, assertionClaimsSchema, nowSeconds);
  if (claims.exp - claims.iat > MAX_ASSERTION_TTL_SECONDS) throw new SsoError("Assertion invalida.");
  consumeJti(claims.jti, claims.exp, nowSeconds);
  return claims;
}

export function createSessionToken(claims: AssertionClaims, nowSeconds = Math.floor(Date.now() / 1000)) {
  const session: SessionClaims = {
    ...claims,
    aud: "academy-session",
    jti: randomUUID(),
    iat: nowSeconds,
    exp: nowSeconds + SESSION_TTL_SECONDS,
  };
  const header = Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url");
  const payload = Buffer.from(JSON.stringify(session)).toString("base64url");
  return `eva.${header}.${payload}.${sign(`${header}.${payload}`, secret())}`;
}

export function verifySessionToken(token: string, nowSeconds = Math.floor(Date.now() / 1000)): SessionClaims | null {
  if (!token.startsWith("eva.")) return null;
  try {
    return verifyToken(token.slice(4), sessionClaimsSchema, nowSeconds);
  } catch {
    return null;
  }
}

/** supervisor ou acima = gestor no Academy; c_level/admin = admin. */
export function academyRoleFromEva(role: EvaRole): "seller" | "manager" | "admin" {
  if (role === "c_level" || role === "admin") return "admin";
  if (role === "seller") return "seller";
  return "manager";
}

// Reconferencia do perfil ativo na EVA: a sessao dura 12 h, mas quem foi desativado
// nao pode continuar entrando. Cache no servidor por jti da sessao (Server Components
// nao gravam cookie, e o cache nao pode ser adulterado pelo cliente). Reinicio do
// processo zera o cache e forca nova conferencia.
export const RECHECK_INTERVAL_SECONDS = 15 * 60;
export type AcademyRoleName = "seller" | "manager" | "admin";
type SessionCheck = { at: number; role?: AcademyRoleName };
const lastChecked = new Map<string, SessionCheck>();

/** Papel resolvido pelo banco na ultima conferencia (nunca o claim do cookie). */
export function checkedSessionRole(jti: string): AcademyRoleName | undefined {
  return lastChecked.get(jti)?.role;
}

/**
 * Roda `check` se passaram 15 min da ultima conferencia. Se `check` recusar, derruba a sessao (false).
 * `check` pode devolver o papel resolvido no banco; ele fica guardado junto da conferencia.
 */
export async function ensureSessionStillActive(
  claims: SessionClaims,
  check: () => Promise<{ role: AcademyRoleName } | void>,
  nowSeconds = Math.floor(Date.now() / 1000),
): Promise<boolean> {
  for (const [id, entry] of lastChecked) if (entry.at + SESSION_TTL_SECONDS <= nowSeconds) lastChecked.delete(id);
  const last = lastChecked.get(claims.jti);
  if (last !== undefined && nowSeconds - last.at < RECHECK_INTERVAL_SECONDS) return true;
  let role: AcademyRoleName | undefined;
  try {
    const result = await check();
    role = result ? result.role : undefined;
  } catch {
    lastChecked.delete(claims.jti);
    return false;
  }
  lastChecked.set(claims.jti, { at: nowSeconds, role });
  return true;
}

/** Marca a sessao como recem conferida (login ja chamou eva_ensure_profile). */
export function markSessionChecked(jti: string, nowSeconds = Math.floor(Date.now() / 1000), role?: AcademyRoleName) {
  lastChecked.set(jti, { at: nowSeconds, role });
}

export function resetSessionChecksForTests() {
  lastChecked.clear();
}
