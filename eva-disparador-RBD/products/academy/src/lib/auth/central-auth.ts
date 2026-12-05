import "server-only";

import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { z } from "zod";
import type { Seller } from "@/lib/types";
import { getAcademyAccess } from "@/lib/auth/central-access";
import {
  academyProductId,
  academySessionCookie,
  type AcademySession,
  type CentralSession,
} from "@/lib/auth/central-types";
import {
  createSessionToken,
  ensureSessionStillActive,
  markSessionChecked,
  checkedSessionRole,
  type AcademyRoleName,
  verifyAssertion,
  verifySessionToken,
  type SessionClaims,
} from "@/lib/auth/eva-sso";
import { ensureEvaProfile } from "@/lib/auth/eva-profile";
import { getSellerForSession, sellerFromSessionOnly } from "@/lib/repositories/academy-repository";

// Login unico pela EVA: o app nao tem login proprio. Sessao = cookie assinado
// criado em /auth/sso a partir do assertion da Edge academy-sso-handoff.

export const centralUserInputSchema = z.object({
  name: z.string().trim().min(2, "Informe o nome."),
  email: z.string().trim().email("Informe um e-mail valido."),
  loginName: z.string().trim().optional(),
  phone: z.string().trim().optional(),
  cpf: z.string().trim().optional(),
  cnpj: z.string().trim().optional(),
  document: z.string().trim().optional(),
  role: z.enum(["seller", "manager", "admin", "root_admin"]).default("seller"),
  password: z.string().min(10, "A senha inicial precisa ter pelo menos 10 caracteres.").optional(),
  status: z.enum(["active", "suspended"]).optional(),
});

function centralBaseUrl() {
  return (process.env.CENTRAL_AUTH_URL || process.env.GESTOR_USUARIOS_URL || "http://127.0.0.1:4100").replace(/\/$/, "");
}

function isE2eSessionEnabled() {
  return process.env.NODE_ENV !== "production" && process.env.ACADEMY_E2E_SESSION === "true";
}

const e2eSessionPrefix = "e2e-academy-session:";

function e2eCentralSession(token = "e2e-academy-session"): AcademySession {
  const encodedIdentity = token.startsWith(e2eSessionPrefix) ? token.slice(e2eSessionPrefix.length) : "lucas@yatta.academy";
  const email = decodeURIComponent(encodedIdentity || "lucas@yatta.academy").toLowerCase();
  const localName = email.split("@")[0].replace(/[-_.]+/g, " ").replace(/\b\w/g, (letter) => letter.toUpperCase());
  const session: CentralSession = {
    user: {
      id: `e2e-${email.replace(/[^a-z0-9]+/g, "-")}`,
      email,
      name: email === "lucas@yatta.academy" ? "Lucas Ferreira" : `${localName} Tester`,
      role: "operator",
      status: "active",
    },
    products: [
      {
        id: academyProductId,
        name: "YATTA Academy",
        accessLevel: "read",
        modules: {
          academyRole: "seller",
          academyRoot: false,
          canAccessAdmin: false,
          canManageUsers: false,
        },
        constraints: { leadAccessPolicy: "score_based" },
      },
    ],
    token,
    expiresAt: new Date(Date.now() + 12 * 60 * 60 * 1000).toISOString(),
  };
  return toAcademySession(session, token);
}

async function centralFetch<T>(path: string, init: RequestInit = {}) {
  const headers = new Headers(init.headers);
  if (!headers.has("content-type")) headers.set("content-type", "application/json");
  const response = await fetch(`${centralBaseUrl()}${path}`, {
    ...init,
    cache: "no-store",
    headers,
  });
  const data: unknown = await response.json().catch(() => ({}));
  if (!response.ok) {
    const message = typeof data === "object" && data && "error" in data && typeof data.error === "string"
      ? data.error
      : "Falha na comunicacao com o Gestor Central.";
    throw new Error(message);
  }
  return data as T;
}

function toAcademySession(session: CentralSession, token: string): AcademySession {
  const access = getAcademyAccess(session, academyProductId);
  if (!access) {
    throw new Error("Seu usuario existe, mas ainda nao tem acesso ao YATTA Academy.");
  }
  if (session.user.status !== "active") {
    throw new Error("Seu usuario central esta suspenso. Fale com um administrador.");
  }
  return { user: session.user, access, token, expiresAt: session.expiresAt };
}

// O papel vem de academy.eva_ensure_profile (banco da EVA), nunca do claim do cookie.
function sessionFromEvaClaims(claims: SessionClaims, token: string, role: AcademyRoleName): AcademySession {
  const session: CentralSession = {
    user: { id: claims.sub, email: claims.email, name: claims.name, role: claims.role, status: "active" },
    products: [
      {
        id: academyProductId,
        name: "YATTA Academy",
        accessLevel: role === "admin" ? "admin" : role === "manager" ? "write" : "read",
        modules: {
          academyRole: role,
          academyRoot: false,
          canAccessAdmin: role !== "seller",
          canManageUsers: role === "admin",
          evaSso: true,
        },
        constraints: { leadAccessPolicy: "score_based" },
      },
    ],
    token,
    expiresAt: new Date(claims.exp * 1000).toISOString(),
  };
  return toAcademySession(session, token);
}

/** Troca o assertion da EVA por sessao do Academy. Uso unico; cria o perfil no primeiro acesso. */
export async function loginWithEvaSso(assertion: string) {
  const claims = verifyAssertion(assertion);
  const profile = await ensureEvaProfile({ id: claims.sub, email: claims.email, name: claims.name, role: claims.role });
  const token = createSessionToken(claims);
  const sessionClaims = verifySessionToken(token);
  if (!sessionClaims) throw new Error("SSO EVA indisponivel.");
  markSessionChecked(sessionClaims.jti, undefined, profile.role);
  return { session: sessionFromEvaClaims(sessionClaims, token, profile.role), token };
}

export async function validateCentralToken(token: string) {
  if (!token) return null;
  if (token.startsWith("eva.")) {
    const claims = verifySessionToken(token);
    if (!claims) return null;
    // A cada 15 min a EVA e consultada de novo; desativado ou sem vinculo derruba a sessao.
    const active = await ensureSessionStillActive(claims, () =>
      ensureEvaProfile({ id: claims.sub, email: claims.email, name: claims.name, role: claims.role }),
    );
    const role = active ? checkedSessionRole(claims.jti) : undefined;
    // Sem papel do banco a sessao nao vale (falha fechada).
    return role ? sessionFromEvaClaims(claims, token, role) : null;
  }
  if (isE2eSessionEnabled() && (token === "e2e-academy-session" || token.startsWith(e2eSessionPrefix))) {
    return e2eCentralSession(token);
  }
  return null;
}

export async function getAcademySession() {
  const cookieStore = await cookies();
  const token = cookieStore.get(academySessionCookie)?.value || "";
  return validateCentralToken(token);
}

export async function requireAcademyUser() {
  const session = await getAcademySession();
  if (!session) redirect("/login");
  return session;
}

export async function requireAcademyAdmin() {
  const session = await requireAcademyUser();
  if (!session.access.canAccessAdmin) redirect("/app/dashboard");
  return session;
}

export async function requireAcademyRootAdmin() {
  const session = await requireAcademyUser();
  if (!session.access.isRootAdmin) redirect("/app/admin");
  return session;
}

export async function sellerFromAcademySession(session: AcademySession): Promise<Seller> {
  return (await getSellerForSession(session)) ?? sellerFromSessionOnly(session);
}

export { academyRoleToCentralGrant } from "@/lib/auth/central-grants";

// Legado do Gestor Central: usado so pelas rotas /api/admin/central-users (F2 remove).
export async function centralAdminFetch<T>(path: string, token: string, init: RequestInit = {}) {
  return centralFetch<T>(path, {
    ...init,
    headers: {
      authorization: `Bearer ${token}`,
      ...(init.headers || {}),
    },
  });
}
