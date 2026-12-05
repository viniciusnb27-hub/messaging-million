// Pure helpers for the EVA -> Academy SSO assertion. No Deno or network
// imports, so the same file runs in the Edge runtime and in vitest.
//
// The Academy (Next.js, POST /auth/sso) verifies an HS256 assertion with
// EVA_SSO_SIGNING_SECRET: aud "academy", alg HS256, exp in the future and iat
// at most 30 s ahead, single use by jti. The assertion travels in a POST body,
// never in the URL. Contract: academy-modulo-contrato.md (secao Login).
// There is no empresa_id: the Academy is one EVA module.

export const ACADEMY_SSO_ACTION = "https://academy.yattatecnologia.com/auth/sso";
export const ASSERTION_TTL_SECONDS = 60;
const MIN_SECRET_BYTES = 32;

export const EVA_ROLES = [
  "seller",
  "supervisor",
  "sales_manager",
  "franchise_manager",
  "c_level",
  "admin",
] as const;
export type EvaRole = (typeof EVA_ROLES)[number];

// Highest first: a user with several roles gets the strongest one.
const ROLE_PRIORITY: readonly EvaRole[] = [
  "admin",
  "c_level",
  "franchise_manager",
  "sales_manager",
  "supervisor",
  "seller",
];

export type AcademyAssertionClaims = {
  iss: "eva";
  aud: "academy";
  sub: string;
  jti: string;
  iat: number;
  exp: number;
  email: string;
  name: string;
  role: EvaRole;
};

export function isAcademySsoEnabled(flag: string | undefined): boolean {
  return flag?.trim() === "true";
}

/** Academy role comes only from EVA data; unknown roles collapse to seller. */
export function evaRoleFor(userRoles: readonly string[]): EvaRole {
  return ROLE_PRIORITY.find((role) => userRoles.includes(role)) ?? "seller";
}

export function buildAcademyClaims(input: {
  userId: string;
  email: string;
  name: string | null;
  role: EvaRole;
  nowSeconds: number;
  jti: string;
}): AcademyAssertionClaims {
  return {
    iss: "eva",
    aud: "academy",
    sub: input.userId,
    jti: input.jti,
    iat: input.nowSeconds,
    exp: input.nowSeconds + ASSERTION_TTL_SECONDS,
    email: input.email,
    name: input.name?.trim() || input.email,
    role: input.role,
  };
}

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function base64UrlJson(value: unknown): string {
  return base64Url(new TextEncoder().encode(JSON.stringify(value)));
}

export async function signAcademyAssertion(
  claims: AcademyAssertionClaims,
  secret: string,
): Promise<string> {
  const key = new TextEncoder().encode(secret);
  if (key.byteLength < MIN_SECRET_BYTES) throw new Error("academy_sso_secret_too_short");
  const header = base64UrlJson({ alg: "HS256", typ: "JWT" });
  const payload = base64UrlJson(claims);
  const hmacKey = await crypto.subtle.importKey(
    "raw",
    key,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    hmacKey,
    new TextEncoder().encode(`${header}.${payload}`),
  );
  return `${header}.${payload}.${base64Url(new Uint8Array(signature))}`;
}
