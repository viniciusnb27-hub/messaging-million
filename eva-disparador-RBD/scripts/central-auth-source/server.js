import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { pbkdf2Sync, randomBytes, createHash, createHmac, timingSafeEqual } from "node:crypto";
import pg from "pg";
import { canAccessTargetUser, canCreateRole as canCreateRoleInHierarchy, isGlobalRole } from "./authorization.js";
import { isMfaRequiredForLogin } from "./mfa-readiness.js";

const { Pool } = pg;
const __dirname = fileURLToPath(new URL(".", import.meta.url));
const rootDir = normalize(join(__dirname, ".."));
const publicDir = join(rootDir, "public");
const port = Number(process.env.PORT || 4100);
const masterEmail = String(process.env.MASTER_EMAIL || "yattatecnologia@gmail.com").toLowerCase();
const masterPassword = process.env.MASTER_PASSWORD || "";
const sessionHours = Number(process.env.SESSION_HOURS || 12);
const sessionIdleMinutes = Number(process.env.SESSION_IDLE_MINUTES || 120);
const ssoMinutes = Number(process.env.SSO_TOKEN_MINUTES || 5);
const maxJsonBytes = Number(process.env.MAX_JSON_BYTES || 64 * 1024);
const sessionCookieName = "gestorusuarios_session";
const publicBasePath = "/gestor-usuarios";
const base32Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

const dbUrl = process.env.SUPABASE_DB_URL || process.env.DATABASE_URL || "";
const pool = dbUrl ? new Pool({ connectionString: dbUrl, ssl: dbUrl.includes("sslmode=require") ? { rejectUnauthorized: false } : undefined }) : null;
// A transient connection reset on an idle PostgreSQL client must not bring
// down the central login process. The pool discards that client and opens a
// new one for the next request; keeping this listener also makes the event
// observable in container logs without exposing connection details.
pool?.on("error", (error) => {
  console.error("[GestorUsuarios] PostgreSQL pool connection error", error?.code || "unknown");
});
const rateBuckets = new Map();
const loginFailures = new Map();
const testDependencies = { query: null, requireAuth: null, syncUserToPortals: null };

const productsSeed = [
  ["gestor_usuarios", "Gestao Central", "Usuarios, acessos, auditoria e tokens temporarios do ecossistema.", process.env.GESTOR_URL || "https://www.yattatecnologia.com/gestor-usuarios/", "active", "shield"],
  ["paglog_one", "ERP - EVA", "Gestao operacional, logistica e financeira na EVA.", process.env.PAGLOG_ONE_URL || "https://erp.yattatecnologia.com", "active", "truck"],
  ["gestor_clinica", "Clinica", "Operacao clinica e equipe de telemedicina, habilitada por cliente.", process.env.GESTOR_CLINICA_SSO_URL || `${(process.env.GESTOR_CLINICA_URL || "https://clinica.yattatecnologia.com").replace(/\/$/, "")}/auth/sso`, "active", "health"],
  ["disparador_freemobi", "CRM - EVA", "Funil comercial, campanhas, agentes e relacionamento na EVA.", process.env.DISPARADOR_FREEMOBI_URL || "https://crm.yattatecnologia.com", "active", "megaphone"],
  ["promocao_ifood", "GESTOR DE MARKETPLACE", "Operacao de marketplace, promocoes, cardapios e canais parceiros.", process.env.PROMO_IFOOD_URL || "https://www.yattatecnologia.com/promocao-ifood/", "active", "marketplace"],
  ["yatta_academy", "Academy", "Treinamentos, certificacoes, onboarding e liberacao de acessos.", process.env.YATTA_ACADEMY_URL || "https://academy.yattatecnologia.com", "active", "academy"],
  ["api_yatta", "GESTOR DE API", "APIs, tokens, integracoes e saude tecnica dos servicos.", process.env.API_YATTA_URL || "https://www.yattatecnologia.com/api-yatta", "active", "api"],
  ["cofre", "Cofre", "Base central de leads, dados, enriquecimento e Receita Federal, com acesso explicito.", process.env.COFRE_URL || "https://core.yattatecnologia.com", "active", "core"],
  ["portal_paciente", "Paciente", "Portal isolado de pacientes, habilitado somente para clientes de saude.", process.env.PORTAL_PACIENTE_URL || "https://paciente.mobimedical.com.br", "active", "user"],
];
const ecosystemProductOrder = ["paglog_one", "disparador_freemobi", "yatta_academy", "cofre", "gestor_clinica", "portal_paciente", "promocao_ifood", "api_yatta"];
const ecosystemProductIds = new Set(ecosystemProductOrder);

function assertDb() {
  if (!pool) throw new Error("Configure SUPABASE_DB_URL no servidor.");
  return pool;
}

async function query(text, params = []) {
  if (testDependencies.query) return testDependencies.query(text, params);
  return assertDb().query(text, params);
}

// The Central database remains available during the cut-over, but passwords
// are progressively moved to Supabase Auth only after a successful CPF/password
// login.  This deliberately avoids bulk password migration and never exposes
// the Supabase service key outside this server process.
const supabaseAuthConfig = {
  url: String(process.env.EVA_SUPABASE_URL || "").replace(/\/+$/, ""),
  serviceRoleKey: String(process.env.EVA_SUPABASE_SERVICE_ROLE_KEY || ""),
  publishableKey: String(process.env.EVA_SUPABASE_PUBLISHABLE_KEY || ""),
};
function supabaseAuthEnabled() {
  return Boolean(supabaseAuthConfig.url && supabaseAuthConfig.serviceRoleKey && supabaseAuthConfig.publishableKey);
}
function validIdentityEmail(value) {
  const email = String(value || "").trim().toLowerCase();
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ? email : "";
}
async function supabaseRequest(path, { method = "GET", body, useServiceKey = true, headers = {} } = {}) {
  const key = useServiceKey ? supabaseAuthConfig.serviceRoleKey : supabaseAuthConfig.publishableKey;
  const response = await fetch(`${supabaseAuthConfig.url}${path}`, {
    method,
    headers: { apikey: key, authorization: `Bearer ${key}`, "content-type": "application/json", ...headers },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const data = await response.json().catch(() => null);
  return { ok: response.ok, status: response.status, data };
}
async function findSupabaseIdentity(centralUserId) {
  if (!supabaseAuthEnabled()) return null;
  const found = await supabaseRequest(`/rest/v1/eva_auth_identities?select=auth_user_id,migration_state&central_user_id=eq.${encodeURIComponent(centralUserId)}&limit=1`);
  if (!found.ok) throw new Error(`supabase_identity_lookup_${found.status}`);
  return found.data?.[0] || null;
}
async function signInWithSupabase(email, password) {
  if (!supabaseAuthEnabled() || !email) return { ok: false, status: 0 };
  return supabaseRequest("/auth/v1/token?grant_type=password", { method: "POST", useServiceKey: false, body: { email, password } });
}
async function touchSupabaseIdentity(centralUserId) {
  await supabaseRequest(`/rest/v1/eva_auth_identities?central_user_id=eq.${encodeURIComponent(centralUserId)}`, {
    method: "PATCH",
    body: { last_authenticated_at: new Date().toISOString(), updated_at: new Date().toISOString() },
    headers: { Prefer: "return=minimal" },
  }).catch(() => {});
}
async function provisionSupabaseIdentity(user, password) {
  const email = validIdentityEmail(user.email);
  if (!email) return { ok: false, reason: "valid_email_required" };
  const existing = await findSupabaseIdentity(user.id);
  if (existing?.migration_state === "active") return { ok: true, authUserId: existing.auth_user_id, migrated: false };

  const profiles = await supabaseRequest(`/rest/v1/profiles?select=id,email,central_user_id&email=eq.${encodeURIComponent(email)}&limit=2`);
  if (!profiles.ok) throw new Error(`supabase_profile_lookup_${profiles.status}`);
  const profile = profiles.data?.[0] || null;
  if (profile?.central_user_id && profile.central_user_id !== user.id) return { ok: false, reason: "profile_already_bound" };

  let authUserId = profile?.id || null;
  if (!authUserId) {
    const created = await supabaseRequest("/auth/v1/admin/users", {
      method: "POST",
      body: { email, password, email_confirm: true, user_metadata: { display_name: String(user.display_name || "").slice(0, 120) } },
    });
    if (!created.ok || !created.data?.id) throw new Error(`supabase_user_create_${created.status}`);
    authUserId = created.data.id;
  } else if (!profile.central_user_id) {
    const bound = await supabaseRequest(`/rest/v1/profiles?id=eq.${encodeURIComponent(authUserId)}`, {
      method: "PATCH",
      body: { central_user_id: user.id },
      headers: { Prefer: "return=minimal" },
    });
    if (!bound.ok) throw new Error(`supabase_profile_bind_${bound.status}`);
  }
  const linked = await supabaseRequest("/rest/v1/eva_auth_identities", {
    method: "POST",
    body: { auth_user_id: authUserId, central_user_id: user.id, cpf_digits: normalizeDocumentDigits(user.cpf).slice(0, 11) || null, migration_state: "active", last_authenticated_at: new Date().toISOString() },
    headers: { Prefer: "resolution=merge-duplicates,return=minimal" },
  });
  if (!linked.ok) throw new Error(`supabase_identity_link_${linked.status}`);
  return { ok: true, authUserId, migrated: true };
}
async function authenticateProgressiveIdentity(user, password) {
  if (!supabaseAuthEnabled()) return { ok: verifySecret(password, user.password_hash), source: "central" };
  const email = validIdentityEmail(user.email);
  try {
    const identity = await findSupabaseIdentity(user.id);
    if (identity?.migration_state === "active") {
      const signedIn = await signInWithSupabase(email, password);
      if (signedIn.ok) {
        await touchSupabaseIdentity(user.id);
        return { ok: true, source: "supabase" };
      }
      // During the controlled transition a password updated through a legacy
      // management screen is reconciled only after it proves valid locally.
      if (!verifySecret(password, user.password_hash)) return { ok: false, source: "supabase" };
      const updated = await supabaseRequest(`/auth/v1/admin/users/${encodeURIComponent(identity.auth_user_id)}`, { method: "PUT", body: { password } });
      if (!updated.ok) throw new Error(`supabase_password_reconcile_${updated.status}`);
      const reconciled = await signInWithSupabase(email, password);
      if (!reconciled.ok) throw new Error(`supabase_password_verify_${reconciled.status}`);
      await touchSupabaseIdentity(user.id);
      return { ok: true, source: "supabase_reconciled" };
    }
    if (!verifySecret(password, user.password_hash)) return { ok: false, source: "central" };
    const provisioned = await provisionSupabaseIdentity(user, password);
    if (!provisioned.ok) return { ok: true, source: "central_pending", reason: provisioned.reason };
    const signedIn = await signInWithSupabase(email, password);
    if (!signedIn.ok) throw new Error(`supabase_initial_verify_${signedIn.status}`);
    return { ok: true, source: "supabase", migrated: provisioned.migrated };
  } catch (error) {
    // Availability problems must not silently invalidate an existing account.
    // The Central hash is used temporarily and the event is auditable.
    if (verifySecret(password, user.password_hash)) return { ok: true, source: "central_deferred", reason: String(error?.message || "supabase_unavailable") };
    return { ok: false, source: "supabase" };
  }
}

const hashConfig = { iterations: 310000, keyLength: 32, digest: "sha256" };
function hashSecret(secret) {
  const salt = randomBytes(16).toString("base64url");
  const hash = pbkdf2Sync(secret, salt, hashConfig.iterations, hashConfig.keyLength, hashConfig.digest).toString("base64url");
  return `pbkdf2_sha256$${hashConfig.iterations}$${salt}$${hash}`;
}
function verifySecret(secret, storedHash) {
  if (!secret || !storedHash) return false;
  const [algorithm, iterations, salt, expectedHash] = String(storedHash).split("$");
  if (algorithm !== "pbkdf2_sha256" || !iterations || !salt || !expectedHash) return false;
  const actual = Buffer.from(pbkdf2Sync(secret, salt, Number(iterations), hashConfig.keyLength, hashConfig.digest).toString("base64url"));
  const expected = Buffer.from(expectedHash);
  return actual.length === expected.length && timingSafeEqual(actual, expected);
}
function tokenHash(token) {
  return createHash("sha256").update(token).digest("base64url");
}
function csrfToken(token) {
  const secret = process.env.CENTRAL_API_KEY || masterPassword || "gestorusuarios";
  return createHmac("sha256", secret).update(`csrf:${tokenHash(token)}`).digest("base64url");
}
function validCsrf(req, auth) {
  if (["GET", "HEAD", "OPTIONS"].includes(req.method || "GET")) return true;
  if (req.headers.authorization?.replace(/^Bearer\s+/i, "")) return true;
  return String(req.headers["x-csrf-token"] || "") === csrfToken(auth.token);
}
function parseCookies(req) {
  const cookie = String(req.headers.cookie || "");
  return Object.fromEntries(cookie.split(";").map((item) => {
    const [key, ...value] = item.trim().split("=");
    return [key, decodeURIComponent(value.join("=") || "")];
  }).filter(([key]) => key));
}
function cookieHeader(name, value, req, maxAgeSeconds = sessionHours * 60 * 60) {
  const host = String(req.headers.host || "");
  const secure = !host.startsWith("localhost") && !host.startsWith("127.0.0.1");
  return `${name}=${encodeURIComponent(value)}; Path=/; Max-Age=${maxAgeSeconds}; HttpOnly; SameSite=Lax${secure ? "; Secure" : ""}`;
}
function clearCookieHeader(name, req) {
  return cookieHeader(name, "", req, 0);
}
function clientIp(req) {
  return String(req.headers["x-forwarded-for"] || req.socket?.remoteAddress || "unknown").split(",")[0].trim();
}
function rateLimit(req, bucket, { limit, windowMs }) {
  const key = `${bucket}:${clientIp(req)}`;
  const now = Date.now();
  const current = rateBuckets.get(key);
  if (!current || current.resetAt <= now) {
    rateBuckets.set(key, { count: 1, resetAt: now + windowMs });
    return null;
  }
  current.count += 1;
  if (current.count > limit) {
    return Math.max(1, Math.ceil((current.resetAt - now) / 1000));
  }
  return null;
}
function emailLoginBlock(email) {
  const current = loginFailures.get(email);
  if (!current || current.blockedUntil <= Date.now()) return 0;
  return Math.ceil((current.blockedUntil - Date.now()) / 1000);
}
function registerLoginFailure(email) {
  const key = String(email || "unknown").toLowerCase();
  const now = Date.now();
  const current = loginFailures.get(key);
  const next = !current || current.resetAt <= now
    ? { count: 1, resetAt: now + 15 * 60000, blockedUntil: 0 }
    : { ...current, count: current.count + 1 };
  if (next.count >= 10) next.blockedUntil = now + 30 * 60000;
  loginFailures.set(key, next);
}
function clearLoginFailures(email) {
  loginFailures.delete(String(email || "").toLowerCase());
}
function normalizeDocumentDigits(value) {
  return String(value || "").replace(/\D/g, "");
}
function isValidCpf(value) {
  const digits = normalizeDocumentDigits(value);
  if (!/^\d{11}$/.test(digits) || /^(\d)\1{10}$/.test(digits)) return false;
  const digitAt = (length) => {
    let total = 0;
    for (let index = 0; index < length - 1; index += 1) total += Number(digits[index]) * (length - index);
    const remainder = (total * 10) % 11;
    return remainder === 10 ? 0 : remainder;
  };
  return digitAt(10) === Number(digits[9]) && digitAt(11) === Number(digits[10]);
}
async function hasCpfConflict(cpf, excludedUserId = null) {
  if (!cpf) return false;
  const result = await query(
    `select id from public.central_users
      where nullif(regexp_replace(coalesce(cpf, ''), '\\D', '', 'g'), '')=$1
        and ($2::uuid is null or id<>$2::uuid)
      limit 1`,
    [cpf, excludedUserId],
  );
  return Boolean(result.rows[0]);
}
function loginFailureKey(identifier) {
  const value = String(identifier || "").trim().toLowerCase();
  const digits = normalizeDocumentDigits(value);
  return digits.length === 11 || digits.length === 14 ? digits : value;
}
async function findCentralUserByIdentifier(identifier) {
  const value = String(identifier || "").trim();
  if (!value) return null;
  const digits = normalizeDocumentDigits(value);
  const found = await query(
    `select *
     from public.central_users
     where lower(email)=lower($1)
        or lower(coalesce(login_name, ''))=lower($1)
        or ($2 <> '' and regexp_replace(coalesce(document, ''), '\\D', '', 'g')=$2)
        or ($2 <> '' and regexp_replace(coalesce(cpf, ''), '\\D', '', 'g')=$2)
        or ($2 <> '' and regexp_replace(coalesce(cnpj, ''), '\\D', '', 'g')=$2)
     order by case when lower(email)=lower($1) then 0 else 1 end
     limit 1`,
    [value.toLowerCase(), digits],
  );
  return found.rows[0] || null;
}
setInterval(() => {
  const now = Date.now();
  for (const [key, value] of rateBuckets.entries()) {
    if (value.resetAt <= now) rateBuckets.delete(key);
  }
  for (const [key, value] of loginFailures.entries()) {
    if (value.resetAt <= now && value.blockedUntil <= now) loginFailures.delete(key);
  }
}, 60000).unref();
function securityHeaders(extra = {}) {
  return {
    "x-content-type-options": "nosniff",
    "x-frame-options": "DENY",
    "referrer-policy": "same-origin",
    "permissions-policy": "camera=(), microphone=(), geolocation=()",
    "content-security-policy": "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'",
    ...extra,
  };
}
function passwordPolicyError(password) {
  const value = String(password || "");
  if (value.length < 10) return "A senha precisa ter pelo menos 10 caracteres.";
  if (!/[a-z]/.test(value)) return "A senha precisa ter letra minuscula.";
  if (!/[A-Z]/.test(value)) return "A senha precisa ter letra maiuscula.";
  if (!/\d/.test(value)) return "A senha precisa ter numero.";
  if (!/[^A-Za-z0-9]/.test(value)) return "A senha precisa ter caractere especial.";
  return "";
}
function base32Encode(buffer) {
  let bits = "";
  for (const byte of buffer) bits += byte.toString(2).padStart(8, "0");
  return bits.match(/.{1,5}/g)?.map((chunk) => base32Alphabet[Number.parseInt(chunk.padEnd(5, "0"), 2)]).join("") || "";
}
function base32Decode(value) {
  const clean = String(value || "").replace(/=+$/g, "").replace(/\s+/g, "").toUpperCase();
  let bits = "";
  for (const char of clean) {
    const index = base32Alphabet.indexOf(char);
    if (index < 0) continue;
    bits += index.toString(2).padStart(5, "0");
  }
  const bytes = bits.match(/.{8}/g)?.map((chunk) => Number.parseInt(chunk, 2)) || [];
  return Buffer.from(bytes);
}
function generateTotpSecret() {
  return base32Encode(randomBytes(20));
}
function totpCode(secret, counter = Math.floor(Date.now() / 30000)) {
  const key = base32Decode(secret);
  const message = Buffer.alloc(8);
  message.writeBigUInt64BE(BigInt(counter));
  const hmac = createHmac("sha1", key).update(message).digest();
  const offset = hmac[hmac.length - 1] & 0x0f;
  const binary = ((hmac[offset] & 0x7f) << 24) | ((hmac[offset + 1] & 0xff) << 16) | ((hmac[offset + 2] & 0xff) << 8) | (hmac[offset + 3] & 0xff);
  return String(binary % 1_000_000).padStart(6, "0");
}
function verifyTotp(secret, code) {
  const value = String(code || "").replace(/\D/g, "");
  if (value.length !== 6 || !secret) return false;
  const counter = Math.floor(Date.now() / 30000);
  for (let drift = -1; drift <= 1; drift += 1) {
    const expected = Buffer.from(totpCode(secret, counter + drift));
    const actual = Buffer.from(value);
    if (expected.length === actual.length && timingSafeEqual(expected, actual)) return true;
  }
  return false;
}
function safeUser(row) {
  if (!row) return null;
  return {
    id: row.id,
    email: row.email,
    name: row.display_name,
    phone: row.phone,
    document: row.document,
    cpf: row.cpf,
    cnpj: row.cnpj,
    loginName: row.login_name,
    role: row.role,
    status: row.status,
    immutable: Boolean(row.immutable),
    resellerId: row.reseller_id,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    lastLoginAt: row.last_login_at,
    mfaEnabled: Boolean(row.mfa_enabled_at),
  };
}
function cleanMetadata(value = {}) {
  const blocked = new Set(["password", "senha", "token", "authorization", "cookie", "secret", "service_role"]);
  const output = {};
  for (const [key, item] of Object.entries(value || {})) output[key] = blocked.has(key.toLowerCase()) ? "[redacted]" : item;
  return output;
}
async function writeAudit(actor, eventType, entityType, entityId, metadata, req) {
  try {
    await query(
      `insert into public.central_audit_logs (actor_user_id, actor_email, event_type, entity_type, entity_id, metadata, ip_address, user_agent)
       values ($1,$2,$3,$4,$5,$6,$7,$8)`,
      [actor?.id || null, actor?.email || null, eventType, entityType || null, entityId || null, cleanMetadata(metadata), req?.headers?.["x-forwarded-for"] || req?.socket?.remoteAddress || null, req?.headers?.["user-agent"] || null],
    );
  } catch {}
}
async function ensureSystem() {
  if (!masterPassword) throw new Error("MASTER_PASSWORD precisa estar configurado no servidor.");
  const schema = (await readFile(join(rootDir, "supabase", "central-auth.sql"), "utf8")).replace(/^\uFEFF/, "");
  await query(schema);
  await query("alter table public.central_users add column if not exists mfa_secret text");
  await query("alter table public.central_users add column if not exists mfa_enabled_at timestamptz");
  await query("alter table public.central_users add column if not exists cpf text");
  await query("alter table public.central_users add column if not exists cnpj text");
  await query("alter table public.central_users add column if not exists login_name text");
  await query("create index if not exists central_users_login_name_idx on public.central_users(lower(login_name))");
  await query("create index if not exists central_users_document_idx on public.central_users(document)");
  await query("create index if not exists central_users_cpf_idx on public.central_users(cpf)");
  await query("create unique index if not exists central_users_cpf_normalized_unique_idx on public.central_users ((nullif(regexp_replace(coalesce(cpf, ''), '\\D', '', 'g'), ''))) where nullif(regexp_replace(coalesce(cpf, ''), '\\D', '', 'g'), '') is not null");
  await query("create index if not exists central_users_cnpj_idx on public.central_users(cnpj)");
  await query("alter table public.central_sessions add column if not exists last_seen_at timestamptz not null default now()");
  await query("alter table public.central_sessions add column if not exists support_actor_user_id uuid references public.central_users(id)");
  await query(
    `create table if not exists public.central_academy_registrations (
       user_id uuid primary key references public.central_users(id) on delete cascade,
       created_at timestamptz not null default now(),
       revoked_at timestamptz
     )`,
  );
  await query(
    `insert into public.central_user_product_memberships (user_id, product_id, organization_id, access_level, modules, constraints)
     select up.user_id, up.product_id,
            coalesce(up.constraints->>'organizationId', up.constraints->>'empresaId'),
            up.access_level, up.modules, up.constraints
       from public.central_user_products up
      where coalesce(up.constraints->>'organizationId', up.constraints->>'empresaId') is not null
     on conflict (user_id, product_id, organization_id) do nothing`,
  );
  for (const product of productsSeed) {
    await query(
      `insert into public.central_products (id, name, description, url, status, icon)
       values ($1,$2,$3,$4,$5,$6)
       on conflict (id) do update set name=excluded.name, description=excluded.description, url=excluded.url, status=excluded.status, icon=excluded.icon, updated_at=now()`,
      product,
    );
  }
  const existing = await query("select * from public.central_users where lower(email)=lower($1) limit 1", [masterEmail]);
  let master = existing.rows[0];
  if (!master) {
    const created = await query(
      `insert into public.central_users (email, display_name, role, status, immutable, password_hash)
       values ($1, 'Yatta Tecnologia', 'master', 'active', true, $2) returning *`,
      [masterEmail, hashSecret(masterPassword)],
    );
    master = created.rows[0];
    await writeAudit(safeUser(master), "security.seed_master", "central_users", master.id, { email: masterEmail });
  } else if (!master.immutable || master.role !== "master" || master.status !== "active") {
    const updated = await query("update public.central_users set role='master', status='active', immutable=true where id=$1 returning *", [master.id]);
    master = updated.rows[0];
  }
  for (const [productId] of productsSeed) {
    await query(
      `insert into public.central_user_products (user_id, product_id, access_level, modules)
       values ($1,$2,'admin',$3)
       on conflict (user_id, product_id) do update set access_level='admin', modules=excluded.modules, updated_at=now()`,
      [master.id, productId, { all: true }],
    );
  }
}
let setupError = null;
let setupPromise = null;

function isDatabaseConnectionError(error) {
  const message = error instanceof Error ? error.message : String(error || "");
  return /EAI_AGAIN|ENOTFOUND|ECONNREFUSED|ETIMEDOUT|getaddrinfo|connect/i.test(message) &&
    /postgres|database|banco|5432/i.test(message);
}

function publicErrorMessage(error) {
  if (isDatabaseConnectionError(error)) {
    return "Banco de dados temporariamente indisponivel. Tente novamente em alguns segundos.";
  }
  return error instanceof Error ? error.message : "Falha interna.";
}

function errorStatus(error) {
  return isDatabaseConnectionError(error) ? 503 : 500;
}

function startSetup() {
  if (setupPromise) return setupPromise;
  setupPromise = ensureSystem()
    .then(() => {
      setupError = null;
    })
    .catch((error) => {
      setupError = error;
      console.error("[GestorUsuarios] setup error:", error.message);
    })
    .finally(() => {
      setupPromise = null;
    });
  return setupPromise;
}

async function ensureReady() {
  if (setupPromise) await setupPromise;
  if (!setupError) return;
  await startSetup();
  if (setupError) throw setupError;
}

async function readJson(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > maxJsonBytes) throw new Error("Payload JSON excede o limite permitido.");
    chunks.push(chunk);
  }
  if (!chunks.length) return {};
  return JSON.parse(Buffer.concat(chunks).toString("utf8"));
}
function send(res, status, payload, headers = {}) {
  res.writeHead(status, securityHeaders({ "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...headers }));
  res.end(JSON.stringify(payload));
}
async function getUserProducts(userId) {
  const result = await query(
    `select p.*, up.access_level, up.modules, up.constraints,
            coalesce(m.memberships, '[]'::jsonb) as memberships
       from public.central_products p
       left join public.central_user_products up on up.product_id=p.id and up.user_id=$1
       left join lateral (
         select jsonb_agg(jsonb_build_object(
           'organizationId', membership.organization_id,
           'accessLevel', membership.access_level,
           'modules', membership.modules,
           'constraints', membership.constraints
         ) order by membership.organization_id) as memberships
           from public.central_user_product_memberships membership
          where membership.user_id=$1 and membership.product_id=p.id and membership.status='active'
       ) m on true
      where p.status='active' and p.id = any($2::text[])
        and (up.user_id is not null or jsonb_array_length(coalesce(m.memberships, '[]'::jsonb)) > 0)
      order by array_position($2::text[], p.id), p.name`,
    [userId, ecosystemProductOrder],
  );
  return result.rows.map((row) => ({
    id: row.id,
    name: row.name,
    description: row.description,
    url: row.url,
    icon: row.icon,
    accessLevel: row.access_level || (row.memberships?.some((membership) => membership.accessLevel === "admin") ? "admin" : "read"),
    modules: { ...(row.modules || {}), ...(row.memberships?.length ? { memberships: row.memberships } : {}) },
    constraints: row.constraints || (row.memberships?.length ? { organizationIds: row.memberships.map((membership) => membership.organizationId) } : {}),
  }));
}
function objectValue(value) {
  return value && typeof value === "object" && !Array.isArray(value) ? value : {};
}
function hasTenantConstraint(constraints) {
  const values = objectValue(constraints);
  return ["organizationId", "organization_id", "empresaId", "empresa_id", "tenantId", "tenant_id"].some((key) => String(values[key] || "").trim() !== "");
}
function ssoMetadata(user, product, transparent = false) {
  const metadata = {
    accessLevel: product?.accessLevel || product?.access_level || "read",
    modules: objectValue(product?.modules),
    constraints: objectValue(product?.constraints),
    ...(transparent ? { transparent: true } : {}),
  };
  return metadata;
}
async function requireAuth(req) {
  await ensureReady();
  const raw = req.headers.authorization?.replace(/^Bearer\s+/i, "") || parseCookies(req)[sessionCookieName] || "";
  if (!raw) return null;
  const result = await query(
    `select u.*, s.id as session_id, s.created_at as session_created_at, s.last_seen_at as session_last_seen_at, s.expires_at as session_expires_at, s.support_actor_user_id, a.display_name as support_actor_name
     from public.central_sessions s
     join public.central_users u on u.id=s.user_id
     left join public.central_users a on a.id=s.support_actor_user_id
     where s.token_hash=$1
       and s.revoked_at is null
       and s.expires_at > now()
       and s.last_seen_at > now() - ($2::int * interval '1 minute')
       and u.status='active'
     limit 1`,
    [tokenHash(raw), sessionIdleMinutes],
  );
  const user = result.rows[0];
  if (!user) return null;
  await query("update public.central_sessions set last_seen_at=now() where id=$1", [user.session_id]).catch(() => {});
  return { user, safe: safeUser(user), products: await getUserProducts(user.id), token: raw, sessionId: user.session_id, support: user.support_actor_user_id ? { actorId: user.support_actor_user_id, actorName: user.support_actor_name || "Master" } : null };
}
async function authenticateRequest(req) {
  if (testDependencies.requireAuth) return testDependencies.requireAuth(req);
  return requireAuth(req);
}
function canManageUsers(actor) {
  return ["master", "c_level", "admin", "sales_manager", "franchise_manager", "supervisor"].includes(actor?.role);
}
function canCreateRole(actor, role) { return canCreateRoleInHierarchy(actor, role); }
async function listUsers(actor) {
  const users = isGlobalRole(actor.role)
    ? await query("select * from public.central_users order by created_at desc")
    : await query(
      `with recursive managed_users as (
         select * from public.central_users where created_by=$1
         union all
         select child.*
           from public.central_users child
           join managed_users parent on child.created_by=parent.id
       )
       select * from managed_users order by created_at desc`,
      [actor.id],
    );
  const ids = users.rows.map((user) => user.id);
  const grants = ids.length
    ? await query("select * from public.central_user_products where user_id = any($1::uuid[])", [ids])
    : { rows: [] };
  const syncLogs = ids.length
    ? await query(
      `select distinct on (entity_id) entity_id, event_type, metadata, created_at
       from public.central_audit_logs
       where entity_id = any($1::text[]) and event_type like 'sync.%'
       order by entity_id, created_at desc`,
      [ids],
    )
    : { rows: [] };
  return users.rows.map((user) => ({
    ...safeUser(user),
    products: grants.rows.filter((grant) => grant.user_id === user.id).map((grant) => ({ productId: grant.product_id, accessLevel: grant.access_level, modules: grant.modules || {}, constraints: grant.constraints || {} })),
    sync: syncLogs.rows.find((log) => log.entity_id === user.id) || null,
  }));
}
const defaultAcademyGrant = {
  productId: "yatta_academy",
  accessLevel: "read",
  modules: { academyRole: "seller", academyRoot: false, canAccessAdmin: false, canManageUsers: false },
  constraints: {},
};

function normalizedProductGrants(productGrants) {
  const grants = Array.isArray(productGrants) ? productGrants.filter((grant) => grant?.productId) : [];
  return grants.length ? grants : [defaultAcademyGrant];
}

async function saveProductGrants(userId, productGrants) {
  const grants = normalizedProductGrants(productGrants);
  await query("delete from public.central_user_products where user_id=$1", [userId]);
  for (const grant of grants) {
    const level = ["read", "write", "admin"].includes(grant.accessLevel) ? grant.accessLevel : "read";
    await query(
      `insert into public.central_user_products (user_id, product_id, access_level, modules, constraints) values ($1,$2,$3,$4,$5)`,
      [userId, String(grant.productId), level, grant.modules || {}, grant.constraints || {}],
    );
  }
}

function validCentralApiKey(req) {
  const expected = String(process.env.CENTRAL_API_KEY || "");
  const provided = String(req.headers["x-central-api-key"] || "");
  if (!expected || !provided || expected.length !== provided.length) return false;
  return timingSafeEqual(Buffer.from(expected), Buffer.from(provided));
}

function invitationUrl(token) {
  const base = String(process.env.GESTOR_URL || "https://www.yattatecnologia.com/gestor-usuarios/").replace(/\/$/, "");
  return `${base}/convite?token=${encodeURIComponent(token)}`;
}

function normalizedOrganizationId(value) {
  return String(value || "").trim();
}

function productConstraintOrganization(constraints) {
  const values = objectValue(constraints);
  return normalizedOrganizationId(values.organizationId || values.organization_id || values.empresaId || values.empresa_id);
}

async function organizationProductActor(actorUserId, organizationId, productId) {
  const actorId = String(actorUserId || "").trim();
  const organization = normalizedOrganizationId(organizationId);
  if (!actorId || !organization || !["paglog_one", "gestor_clinica"].includes(productId)) return null;
  const found = await query("select * from public.central_users where id=$1 and status='active' limit 1", [actorId]);
  const user = found.rows[0];
  if (!user) return null;
  if (user.role === "master") return { user, safe: safeUser(user), all: true };
  const grants = await query(
    `select access_level, modules, constraints from public.central_user_product_memberships
     where user_id=$1 and product_id=$2 and organization_id=$3 and status='active'
     limit 1`,
    [user.id, productId, organization],
  );
  const grant = grants.rows[0];
  if (!grant) {
    // Compatibility only for grants created before memberships existed.
    const legacy = await query(
      `select access_level, modules, constraints from public.central_user_products
       where user_id=$1 and product_id=$2
         and coalesce(constraints->>'organizationId', constraints->>'empresaId')=$3
       limit 1`,
      [user.id, productId, organization],
    );
    if (!legacy.rows[0]) return null;
    grants.rows[0] = legacy.rows[0];
  }
  const effectiveGrant = grants.rows[0];
  const role = String(objectValue(effectiveGrant.modules).organizationRole || "").toLowerCase();
  if (effectiveGrant.access_level !== "admin" && !["owner", "manager"].includes(role)) return null;
  return { user, safe: safeUser(user), all: false, grant: effectiveGrant };
}

async function issueUserInvitation(actor, body, req, purpose = "invite") {
  const organizationId = normalizedOrganizationId(body.organizationId);
  const productId = String(body.productId || "").trim();
  const email = String(body.email || "").trim().toLowerCase();
  const displayName = String(body.displayName || body.name || "").trim();
  const cpf = normalizeDocumentDigits(body.cpf).slice(0, 11) || null;
  const loginName = String(body.loginName || email).trim().toLowerCase();
  if (!organizationId || !["paglog_one", "gestor_clinica"].includes(productId) || !email || !email.includes("@") || !displayName) {
    return { status: 400, payload: { error: "Dados do convite invalidos." } };
  }
  if (cpf && !isValidCpf(cpf)) return { status: 400, payload: { error: "CPF invalido." } };
  const accessLevel = ["read", "write", "admin"].includes(String(body.accessLevel)) ? String(body.accessLevel) : "read";
  const requestedConstraints = objectValue(body.constraints);
  const suppliedOrganization = productConstraintOrganization(requestedConstraints);
  if (suppliedOrganization && suppliedOrganization !== organizationId) {
    return { status: 400, payload: { error: "A empresa do convite nao confere com a sessao do administrador." } };
  }
  const constraints = { ...requestedConstraints, organizationId };
  delete constraints.organization_id;
  delete constraints.empresaId;
  delete constraints.empresa_id;
  const modules = objectValue(body.modules);

  const client = await assertDb().connect();
  try {
    await client.query("begin");
    const existing = await client.query("select * from public.central_users where lower(email)=lower($1) limit 1 for update", [email]);
    let user = existing.rows[0];
    if (cpf && !user) {
      const duplicateCpf = await client.query(
        `select id from public.central_users
         where regexp_replace(coalesce(cpf, ''), '\\D', '', 'g')=$1 and ($2::uuid is null or id<>$2)
         limit 1`,
        [cpf, user?.id || null],
      );
      if (duplicateCpf.rows[0]) {
        await client.query("rollback");
        return { status: 409, payload: { error: "CPF ja esta vinculado a outra identidade." } };
      }
    }
    if (!user) {
      const created = await client.query(
        `insert into public.central_users (email, display_name, cpf, login_name, role, status, created_by, password_hash)
         values ($1,$2,$3,$4,'client','suspended',$5,$6) returning *`,
        [email, displayName, cpf, loginName || email, actor.safe.id, hashSecret(randomBytes(32).toString("base64url"))],
      );
      user = created.rows[0];
    }
    await client.query(
      `insert into public.central_user_product_memberships (user_id, product_id, organization_id, access_level, modules, constraints)
       values ($1,$2,$3,$4,$5,$6)
       on conflict (user_id, product_id, organization_id) do update
       set access_level=excluded.access_level, modules=excluded.modules, constraints=excluded.constraints, status='active', updated_at=now()`,
      [user.id, productId, organizationId, accessLevel, modules, constraints],
    );
    await client.query(
      `update public.central_user_invitations set revoked_at=now()
       where user_id=$1 and product_id=$2 and organization_id=$3 and purpose=$4
         and used_at is null and revoked_at is null`,
      [user.id, productId, organizationId, purpose],
    );
    const rawToken = randomBytes(32).toString("base64url");
    const expiresAt = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();
    const invitation = await client.query(
      `insert into public.central_user_invitations (user_id, product_id, organization_id, purpose, token_hash, expires_at, created_by)
       values ($1,$2,$3,$4,$5,$6,$7) returning id, expires_at`,
      [user.id, productId, organizationId, purpose, tokenHash(rawToken), expiresAt, actor.safe.id],
    );
    await client.query("commit");
    await writeAudit(actor.safe, `user.${purpose}_issued`, "central_users", user.id, { productId, organizationId, invitationId: invitation.rows[0].id }, req);
    return {
      status: 201,
      payload: {
        data: {
          id: user.id,
          email: user.email,
          status: user.status === "active" ? "active" : "invited",
          invitationId: invitation.rows[0].id,
          expiresAt: invitation.rows[0].expires_at,
          invitationUrl: invitationUrl(rawToken),
        },
      },
    };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function redeemInvitation(body, req) {
  const rawToken = String(body.token || "");
  const password = String(body.password || "");
  const passwordError = passwordPolicyError(password);
  if (!rawToken || passwordError) return { status: 400, payload: { error: passwordError || "Convite invalido." } };
  const client = await assertDb().connect();
  try {
    await client.query("begin");
    const invitation = await client.query(
      `select i.*, u.email from public.central_user_invitations i
       join public.central_users u on u.id=i.user_id
       where i.token_hash=$1 and i.used_at is null and i.revoked_at is null and i.expires_at > now()
       limit 1 for update`,
      [tokenHash(rawToken)],
    );
    const row = invitation.rows[0];
    if (!row) {
      await client.query("rollback");
      return { status: 400, payload: { error: "Convite invalido ou expirado." } };
    }
    await client.query("update public.central_users set password_hash=$2, status='active' where id=$1", [row.user_id, hashSecret(password)]);
    await client.query("update public.central_sessions set revoked_at=now() where user_id=$1 and revoked_at is null", [row.user_id]);
    await client.query("update public.central_user_invitations set used_at=now() where id=$1", [row.id]);
    await client.query("commit");
    await writeAudit(null, `user.${row.purpose}_redeemed`, "central_users", row.user_id, { productId: row.product_id, organizationId: row.organization_id }, req);
    return { status: 200, payload: { ok: true } };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function authorizeProductUser(userId, productId, organizationId = "") {
  const user = await query("select * from public.central_users where id=$1 and status='active' limit 1", [userId]);
  const row = user.rows[0];
  if (!row) return null;
  const platformGrant = await query(
    `select p.*, up.access_level, up.modules, up.constraints
     from public.central_user_products up join public.central_products p on p.id=up.product_id
     where up.user_id=$1 and up.product_id=$2 and p.status='active' limit 1`,
    [row.id, productId],
  );
  // Clinical products are always tenant-scoped.  A platform-wide grant was
  // useful during the first MobiMedical rollout, but would otherwise let an
  // administrator enter every future clinic tenant.  Keep global grants for
  // the non-clinical EVA products while requiring a membership (or an exact
  // legacy tenant constraint) for Clinic and Patient.
  const tenantScopedProduct = ["gestor_clinica", "portal_paciente"].includes(productId);
  if (platformGrant.rows[0] && !tenantScopedProduct && !hasTenantConstraint(platformGrant.rows[0].constraints)) {
    return { user: safeUser(row), productId, metadata: ssoMetadata(safeUser(row), platformGrant.rows[0]) };
  }
  const organization = normalizedOrganizationId(organizationId);
  if (!organization) return null;
  const membership = await query(
    `select p.*, membership.access_level, membership.modules, membership.constraints
       from public.central_user_product_memberships membership
       join public.central_products p on p.id=membership.product_id
      where membership.user_id=$1 and membership.product_id=$2 and membership.organization_id=$3
        and membership.status='active' and p.status='active'
      limit 1`,
    [row.id, productId, organization],
  );
  if (membership.rows[0]) return { user: safeUser(row), productId, metadata: ssoMetadata(safeUser(row), membership.rows[0]) };
  // Backward compatibility while the additive migration is rolled out.
  const legacy = platformGrant.rows[0];
  if (legacy && productConstraintOrganization(legacy.constraints) === organization) {
    return { user: safeUser(row), productId, metadata: ssoMetadata(safeUser(row), legacy) };
  }
  return null;
}

const stepUpActions = new Set([
  "cofre:api-key:create", "cofre:api-key:revoke", "cofre:gateway:update", "cofre:secret:read", "cofre:secret:write",
  "paglog:credential:update", "paglog:gateway:update", "paglog:user-grant:update", "identity:product-grant:update",
]);

async function issueStepUp(body, req) {
  const userId = String(body.actorUserId || "").trim();
  const productId = String(body.productId || "").trim();
  const action = String(body.action || "").trim().slice(0, 120);
  const organizationId = normalizedOrganizationId(body.organizationId);
  const password = String(body.password || "");
  if (!userId || !productId || !action || !password || !stepUpActions.has(action)) return { status: 400, payload: { error: "Dados de reautenticacao invalidos." } };
  const user = await query("select * from public.central_users where id=$1 and status='active' limit 1", [userId]);
  const row = user.rows[0];
  if (!row || !verifySecret(password, row.password_hash)) {
    await writeAudit(row ? safeUser(row) : null, "security.step_up_failed", "central_users", userId || null, { productId, action, organizationId }, req);
    return { status: 401, payload: { error: "Senha invalida." } };
  }
  const authorization = await authorizeProductUser(userId, productId, organizationId);
  if (!authorization) return { status: 403, payload: { error: "Produto nao liberado para este usuario." } };
  const rawToken = randomBytes(32).toString("base64url");
  const expiresAt = new Date(Date.now() + 10 * 60 * 1000).toISOString();
  await query(
    `insert into public.central_step_up_tokens (user_id, product_id, action, organization_id, token_hash, expires_at)
     values ($1,$2,$3,$4,$5,$6)`,
    [userId, productId, action, organizationId || null, tokenHash(rawToken), expiresAt],
  );
  await writeAudit(safeUser(row), "security.step_up_issued", "central_users", userId, { productId, action, organizationId }, req);
  return { status: 200, payload: { token: rawToken, expiresAt } };
}

async function validateStepUp(body, req) {
  const token = String(body.token || "");
  const userId = String(body.actorUserId || "").trim();
  const productId = String(body.productId || "").trim();
  const action = String(body.action || "").trim();
  const organizationId = normalizedOrganizationId(body.organizationId);
  if (!token || !userId || !productId || !action || !stepUpActions.has(action)) return { status: 400, payload: { error: "Comprovante de reautenticacao invalido." } };
  const result = await query(
    `update public.central_step_up_tokens set used_at=now()
     where token_hash=$1 and user_id=$2 and product_id=$3 and action=$4
       and coalesce(organization_id, '')=coalesce($5, '')
       and used_at is null and expires_at > now()
     returning id`,
    [tokenHash(token), userId, productId, action, organizationId || null],
  );
  if (!result.rows[0]) return { status: 401, payload: { error: "Comprovante de reautenticacao invalido ou expirado." } };
  await writeAudit({ id: userId }, "security.step_up_consumed", "central_step_up_tokens", String(result.rows[0].id), { productId, action, organizationId }, req);
  return { status: 200, payload: { ok: true } };
}

function validAcademyRegistrationKey(req) {
  const expected = String(process.env.ACADEMY_REGISTRATION_API_KEY || "");
  const provided = String(req.headers["x-academy-registration-key"] || "");
  if (!expected || !provided || expected.length !== provided.length) return false;
  return timingSafeEqual(Buffer.from(expected), Buffer.from(provided));
}

function academySellerGrant() {
  return {
    productId: "yatta_academy",
    accessLevel: "read",
    modules: {
      academyRole: "seller",
      academyRoot: false,
      canManageUsers: false,
      canAccessAdmin: false,
      trainingTracks: ["mobimedical"],
    },
    constraints: { leadAccessPolicy: "score_based" },
  };
}

async function createAcademySellerRegistration(body, req) {
  const email = String(body.email || "").trim().toLowerCase();
  const name = String(body.name || "").trim();
  const password = String(body.password || "");
  const phone = String(body.phone || "").trim().slice(0, 30) || null;
  if (!email || !email.includes("@") || !name || !password) {
    return { status: 400, payload: { error: "Dados de cadastro invalidos." } };
  }
  const passwordError = passwordPolicyError(password);
  if (passwordError) return { status: 400, payload: { error: passwordError } };

  const client = await assertDb().connect();
  try {
    await client.query("begin");
    const existing = await client.query("select id from public.central_users where lower(email)=lower($1) limit 1 for update", [email]);
    if (existing.rows[0]) {
      await client.query("rollback");
      return { status: 409, payload: { error: "Cadastro indisponivel para esta identidade." } };
    }
    const created = await client.query(
      `insert into public.central_users (email, display_name, phone, login_name, role, status, password_hash)
       values ($1,$2,$3,$4,'operator','active',$5) returning *`,
      [email, name, phone, email, hashSecret(password)],
    );
    const user = created.rows[0];
    const grant = academySellerGrant();
    await client.query(
      `insert into public.central_user_products (user_id, product_id, access_level, modules, constraints)
       values ($1,$2,$3,$4,$5)`,
      [user.id, grant.productId, grant.accessLevel, grant.modules, grant.constraints],
    );
    await client.query("insert into public.central_academy_registrations (user_id) values ($1)", [user.id]);
    await client.query("commit");
    await writeAudit(null, "academy.seller_registration", "central_users", user.id, { email, productId: grant.productId }, req);
    return { status: 201, payload: { data: safeUser(user) } };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    if (error?.code === "23505") return { status: 409, payload: { error: "Cadastro indisponivel para esta identidade." } };
    throw error;
  } finally {
    client.release();
  }
}

async function revokeAcademySellerRegistration(userId, req) {
  const client = await assertDb().connect();
  try {
    await client.query("begin");
    const registered = await client.query(
      `select r.user_id from public.central_academy_registrations r
       join public.central_users u on u.id=r.user_id
       where r.user_id=$1 and r.revoked_at is null and u.role='operator'
       limit 1 for update`,
      [userId],
    );
    if (!registered.rows[0]) {
      await client.query("rollback");
      return { status: 404, payload: { error: "Cadastro Academy nao encontrado." } };
    }
    await client.query("update public.central_sessions set revoked_at=now() where user_id=$1 and revoked_at is null", [userId]);
    await client.query("delete from public.central_user_products where user_id=$1", [userId]);
    await client.query("update public.central_users set status='suspended' where id=$1", [userId]);
    await client.query("update public.central_academy_registrations set revoked_at=now() where user_id=$1", [userId]);
    await client.query("commit");
    await writeAudit(null, "academy.seller_registration_revoked", "central_users", userId, {}, req);
    return { status: 200, payload: { ok: true } };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

function integrationDocs(productId) {
  const common = [
    { method: "GET", path: "/api/health", description: "Verifica disponibilidade do servico." },
  ];
  const docs = {
    gestor_usuarios: [
      ...common,
      { method: "POST", path: "/api/auth/login", description: "Autentica usuario central." },
      { method: "GET", path: "/api/users", description: "Lista usuarios centralizados conforme perfil." },
      { method: "POST", path: "/api/server/users", description: "Replica usuario criado por outro portal." },
      { method: "POST", path: "/api/sso/token", description: "Emite token SSO temporario para produto liberado." },
      { method: "POST", path: "/api/sso/validate", description: "Valida token SSO entre servidores." },
    ],
    cofre: [
      ...common,
      { method: "GET", path: "/api/central/*", description: "Proxy autenticado para consumo do GestorUsuarios." },
      { method: "POST", path: "/api/central/server/users", description: "Fluxo de criacao/replicacao central." },
    ],
    promocao_ifood: [
      ...common,
      { method: "POST", path: "/auth/sso", description: "Recebe token SSO do GestorUsuarios." },
      { method: "POST", path: "/server/users", description: "Recebe sincronizacao reversa do GestorUsuarios." },
      { method: "POST", path: "/admin/users", description: "Cria cliente e replica para o GestorUsuarios." },
      { method: "POST", path: "/client/team", description: "Cria usuario de equipe do restaurante." },
    ],
    eva_pendencias: [
      ...common,
      { method: "POST", path: "/api/auth/sso", description: "Recebe token SSO do GestorUsuarios." },
      { method: "GET", path: "/api/board", description: "Lista pendencias EVA, CTO e Yatta." },
      { method: "POST", path: "/api/vps/analyze", description: "Analisa processos do VPS sob demanda." },
    ],
    api_yatta: [
      ...common,
      { method: "GET", path: "/api/integrations", description: "Lista documentacao e saude das integracoes." },
    ],
    disparador_freemobi: [
      ...common,
      { method: "POST", path: "/functions/v1/central-auth-bridge", description: "Autentica via Gestor Central e cria sessao tecnica do Supabase." },
      { method: "POST", path: "/functions/v1/central-user-sync", description: "Recebe sincronizacao reversa de usuarios do Gestor Central." },
      { method: "GET", path: "/login", description: "Entrada do produto Disparador Freemobi." },
    ],
  };
  return docs[productId] || common;
}

async function checkIntegrationHealth(product) {
  const startedAt = Date.now();
  const url = String(product.url || "");
  if (!/^https?:\/\//i.test(url)) {
    return { ok: true, status: "local", latencyMs: Date.now() - startedAt };
  }
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 3500);
  try {
    const response = await fetch(url, { method: "GET", signal: controller.signal, redirect: "manual" });
    return { ok: response.status < 500, status: String(response.status), latencyMs: Date.now() - startedAt };
  } catch (error) {
    return { ok: false, status: error.name === "AbortError" ? "timeout" : "erro", latencyMs: Date.now() - startedAt };
  } finally {
    clearTimeout(timeout);
  }
}

async function syncUserToPortalsImpl(actor, user, productGrants = [], req) {
  const grants = Array.isArray(productGrants) ? productGrants : [];
  const syncTargets = [
    ["promocao_ifood", process.env.PROMO_IFOOD_INTERNAL_URL || "http://promocao-ifood-backend:3000"],
    ["disparador_freemobi", process.env.DISPARADOR_INTERNAL_URL || ""],
  ].filter(([productId]) => grants.some((grant) => grant?.productId === productId));
  if (!syncTargets.length || !process.env.CENTRAL_API_KEY) return { skipped: true };
  const results = [];
  for (const [productId, baseUrl] of syncTargets) {
    const target = String(baseUrl).replace(/\/$/, "");
    if (!target) {
      results.push({ productId, ok: false, error: "DISPARADOR_INTERNAL_URL nao configurado." });
      continue;
    }
    const syncUrl = productId === "disparador_freemobi" ? target : `${target}/server/users`;
    try {
      const response = await fetch(syncUrl, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          "x-central-api-key": process.env.CENTRAL_API_KEY,
        },
        body: JSON.stringify({
          source: "gestor_usuarios",
          actorEmail: actor.email,
          user: safeUser(user),
          metadata: {
            accessLevel: grants.find((grant) => grant?.productId === productId)?.accessLevel,
            modules: grants.find((grant) => grant?.productId === productId)?.modules || {},
            constraints: grants.find((grant) => grant?.productId === productId)?.constraints || {},
          },
        }),
      });
      const data = await response.json().catch(() => ({}));
      await writeAudit(actor, response.ok ? `sync.${productId}.ok` : `sync.${productId}.failed`, "central_users", user.id, { status: response.status, response: data }, req);
      results.push({ productId, ok: response.ok, status: response.status, data });
    } catch (error) {
      await writeAudit(actor, `sync.${productId}.error`, "central_users", user.id, { error: error.message }, req);
      results.push({ productId, ok: false, error: error.message });
    }
  }
  return { ok: results.every((result) => result.ok), results };
}
async function syncUserToPortals(...args) {
  if (testDependencies.syncUserToPortals) return testDependencies.syncUserToPortals(...args);
  return syncUserToPortalsImpl(...args);
}

async function syncProductRevocation(actor, userId, productId, organizationId, req) {
  await query("delete from public.central_sso_tokens where user_id=$1 and product_id=$2", [userId, productId]);
  // Central browser sessions are shared identity sessions. Revoking them makes
  // product removal effective even in consumers that only obtain a new SSO token.
  await query("update public.central_sessions set revoked_at=now() where user_id=$1 and revoked_at is null", [userId]);
  const targetByProduct = {
    disparador_freemobi: String(process.env.DISPARADOR_INTERNAL_URL || "").replace(/\/$/, ""),
  };
  const target = targetByProduct[productId];
  if (!target || !process.env.CENTRAL_API_KEY || productId === "cofre") {
    await writeAudit(actor, "sync.product_revoke.contract", "central_users", userId, { productId, organizationId, delivery: "central-authorizer" }, req);
    return { skipped: true };
  }
  try {
    const targetUser = productId === "disparador_freemobi"
      ? (await query("select * from public.central_users where id=$1 limit 1", [userId])).rows[0]
      : null;
    if (productId === "disparador_freemobi" && !targetUser) {
      throw new Error("Usuario central nao encontrado para revogacao.");
    }
    const response = await fetch(productId === "disparador_freemobi" ? target : `${target}/server/users/revoke`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-central-api-key": process.env.CENTRAL_API_KEY },
      body: JSON.stringify(
        productId === "disparador_freemobi"
          ? {
              source: "gestor_usuarios",
              user: safeUser(targetUser),
              metadata: { revoked: true, productId, organizationId: organizationId || null },
            }
          : { userId, productId, organizationId: organizationId || null, source: "gestor_usuarios" },
      ),
    });
    await writeAudit(actor, response.ok ? "sync.product_revoke.ok" : "sync.product_revoke.failed", "central_users", userId, { productId, organizationId, status: response.status }, req);
    return { ok: response.ok, status: response.status };
  } catch (error) {
    await writeAudit(actor, "sync.product_revoke.error", "central_users", userId, { productId, organizationId, error: error.message }, req);
    return { ok: false, error: error.message };
  }
}

async function syncUserToPromoLegacy(actor, user, productGrants = [], req) {
  const grants = Array.isArray(productGrants) ? productGrants : [];
  const promoGrant = grants.find((grant) => grant?.productId === "promocao_ifood");
  if (!promoGrant || !process.env.CENTRAL_API_KEY) return { skipped: true };
  const target = (process.env.PROMO_IFOOD_INTERNAL_URL || "http://promocao-ifood-backend:3000").replace(/\/$/, "");
  try {
    const response = await fetch(`${target}/server/users`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-central-api-key": process.env.CENTRAL_API_KEY,
      },
      body: JSON.stringify({
        actorEmail: actor?.email,
        user: safeUser(user),
        metadata: { accessLevel: promoGrant.accessLevel, modules: promoGrant.modules || {} },
      }),
    });
    const data = await response.json().catch(() => ({}));
    await writeAudit(actor, response.ok ? "sync.promo_ifood.ok" : "sync.promo_ifood.failed", "central_users", user.id, { status: response.status, response: data }, req);
    return { ok: response.ok, status: response.status, data };
  } catch (error) {
    await writeAudit(actor, "sync.promo_ifood.error", "central_users", user.id, { error: error.message }, req);
    return { ok: false, error: error.message };
  }
}

async function upsertReplicatedUser(actor, body, req) {
  const email = String(body.email || "").trim().toLowerCase();
  const name = String(body.name || body.displayName || email).trim();
  const role = String(body.role || "client").trim();
  const status = ["active", "suspended"].includes(String(body.status)) ? String(body.status) : "active";
  const password = String(body.password || "");
  const cpf = normalizeDocumentDigits(body.cpf).slice(0, 11) || null;
  const cnpj = normalizeDocumentDigits(body.cnpj || body.document).slice(0, 14) || null;
  const loginName = String(body.loginName || body.login_name || email).trim().toLowerCase();
  if (!email || !name) return { status: 400, payload: { error: "Informe nome e email para replicar usuario." } };
  if (password) {
    const passwordError = passwordPolicyError(password);
    if (passwordError) return { status: 400, payload: { error: passwordError } };
  }
  if (!canManageUsers(actor)) return { status: 403, payload: { error: "Ator sem permissao para replicar usuarios." } };
  if (!canCreateRole(actor, role)) return { status: 403, payload: { error: "Ator nao pode atribuir esse papel." } };

  const existing = await query("select * from public.central_users where lower(email)=lower($1) limit 1", [email]);
  let user = existing.rows[0];
  // Replication is also an edit when the e-mail already exists.  Checking only
  // the requested role would let a manager overwrite an unrelated account by
  // submitting its e-mail with a lower role.  Apply the same descendant rule
  // used by the standard user-management route before touching that identity.
  if (user && !canAccessTargetUser(actor, user)) {
    return { status: 403, payload: { error: "Ator nao pode administrar esta identidade." } };
  }
  if (cpf && !isValidCpf(cpf)) return { status: 400, payload: { error: "CPF invalido." } };
  if (cpf && await hasCpfConflict(cpf, user?.id || null)) {
    return { status: 409, payload: { error: "Este CPF ja esta vinculado a outra identidade EVA." } };
  }
  if (user) {
    const passwordHash = password ? hashSecret(password) : user.password_hash;
    const updated = await query(
      `update public.central_users
       set display_name=$2, phone=$3, document=$4, cpf=$5, cnpj=$6, login_name=$7, role=$8, status=$9, password_hash=$10
       where id=$1 returning *`,
      [user.id, name, body.phone || user.phone || null, body.document || user.document || cnpj || cpf || null, cpf || user.cpf || null, cnpj || user.cnpj || null, loginName || user.login_name || null, role, status, passwordHash],
    );
    user = updated.rows[0];
  } else {
    const created = await query(
      `insert into public.central_users (email, display_name, phone, document, cpf, cnpj, login_name, role, status, reseller_id, created_by, password_hash)
       values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) returning *`,
      [
        email,
        name,
        body.phone || null,
        body.document || cnpj || cpf || null,
        cpf,
        cnpj,
        loginName,
        role,
        status,
        actor.role === "reseller" ? actor.id : body.resellerId || null,
        actor.id,
        password ? hashSecret(password) : hashSecret(randomBytes(18).toString("base64url")),
      ],
    );
    user = created.rows[0];
  }
  if (Array.isArray(body.products)) await saveProductGrants(user.id, body.products);
  await writeAudit(actor, "user.replicate", "central_users", user.id, { email, role, source: body.source || "portal", products: body.products || [] }, req);
  return { status: existing.rows[0] ? 200 : 201, payload: { data: { ...safeUser(user), products: body.products || [] } } };
}

const organizationRoles = new Set(["owner", "manager", "supervisor", "seller"]);

function organizationPermissions(role, delegatedOwnerAccess = false) {
  const common = ["clinic:read"];
  if (role === "owner") return [...common, "clinic:write", "users:read", "users:write", "pricing:sale:write", "pricing:cost:read", "pricing:cost:write", "profit:read", "erp:access", "permissions:delegate"];
  if (role === "manager") {
    const permissions = [...common, "clinic:write", "users:read", "users:write", "pricing:sale:write", "erp:access"];
    if (delegatedOwnerAccess) permissions.push("pricing:cost:read", "pricing:cost:write", "profit:read");
    return permissions;
  }
  if (role === "supervisor") return [...common, "clinic:write", "users:read", "erp:access"];
  return [...common, "crm:seller"];
}

function organizationGrant(productId, role, organizationId, delegatedOwnerAccess = false) {
  return {
    productId,
    accessLevel: role === "owner" || role === "manager" ? "admin" : role === "supervisor" ? "write" : "read",
    modules: {
      organizationRole: role,
      permissions: organizationPermissions(role, delegatedOwnerAccess),
      delegatedOwnerAccess: role === "manager" && delegatedOwnerAccess,
    },
    constraints: { organizationId, empresaId: organizationId },
  };
}

async function organizationActor(actorUserId, organizationId) {
  const user = await query("select * from public.central_users where id=$1 and status='active' limit 1", [actorUserId]);
  const row = user.rows[0];
  if (!row) return null;
  if (row.role === "master") return { user: row, safe: safeUser(row), role: "owner", all: true };
  const membership = await query(
    `select modules, constraints from public.central_user_product_memberships
      where user_id=$1 and product_id='gestor_clinica' and organization_id=$2 and status='active' limit 1`,
    [actorUserId, organizationId],
  );
  const legacy = membership.rows[0] ? null : await query(
    `select modules, constraints from public.central_user_products
      where user_id=$1 and product_id='gestor_clinica'
        and coalesce(constraints->>'organizationId', constraints->>'empresaId')=$2 limit 1`,
    [actorUserId, organizationId],
  );
  const grant = membership.rows[0] || legacy?.rows[0];
  if (!grant) return null;
  const role = String(grant.modules?.organizationRole || "");
  if (!organizationRoles.has(role)) return null;
  return { user: row, safe: safeUser(row), role, all: false };
}

async function listOrganizationUsers(organizationId) {
  const result = await query(
    `select distinct on (u.id) u.id, u.email, u.display_name, u.status, u.last_login_at,
            clinic.modules as clinic_modules,
            exists(select 1 from public.central_user_product_memberships erp where erp.user_id=u.id and erp.product_id='paglog_one' and erp.organization_id=$1 and erp.status='active') as erp_enabled
       from public.central_users u
       join public.central_user_product_memberships clinic on clinic.user_id=u.id and clinic.product_id='gestor_clinica' and clinic.organization_id=$1 and clinic.status='active'
      order by u.id, case clinic.modules->>'organizationRole'
        when 'owner' then 1 when 'manager' then 2 when 'supervisor' then 3 else 4 end,
        lower(u.display_name)`,
    [organizationId],
  );
  return result.rows.map((row) => ({
    id: row.id,
    email: row.email,
    name: row.display_name,
    status: row.status,
    lastLoginAt: row.last_login_at,
    organizationRole: row.clinic_modules?.organizationRole || "seller",
    delegatedOwnerAccess: row.clinic_modules?.delegatedOwnerAccess === true,
    erpEnabled: Boolean(row.erp_enabled),
  }));
}

async function saveOrganizationUser(actor, body, req) {
  const organizationId = String(body.organizationId || "").trim();
  const role = String(body.organizationRole || "").trim().toLowerCase();
  const email = String(body.email || "").trim().toLowerCase();
  const name = String(body.name || "").trim();
  const password = String(body.password || "");
  const delegatedOwnerAccess = body.delegatedOwnerAccess === true;
  if (!organizationId || !organizationRoles.has(role) || !email || !email.includes("@") || !name) {
    return { status: 400, payload: { error: "Dados do usuario invalidos." } };
  }
  if (!actor.all && actor.role === "supervisor") return { status: 403, payload: { error: "Supervisor possui somente consulta de usuarios." } };
  if (!actor.all && actor.role === "manager" && !["supervisor", "seller"].includes(role)) {
    return { status: 403, payload: { error: "Gerente pode administrar somente supervisores e vendedores." } };
  }
  if (delegatedOwnerAccess && !actor.all && actor.role !== "owner") {
    return { status: 403, payload: { error: "Somente o dono pode delegar custo e lucro." } };
  }
  if (delegatedOwnerAccess && role !== "manager") return { status: 400, payload: { error: "A delegacao de dono se aplica somente ao gerente." } };
  if (password) {
    const passwordError = passwordPolicyError(password);
    if (passwordError) return { status: 400, payload: { error: passwordError } };
  }
  if (!actor.all && actor.role === "manager") {
    const target = await query(
      `select up.modules from public.central_users u
       join public.central_user_product_memberships up on up.user_id=u.id and up.product_id='gestor_clinica' and up.organization_id=$2 and up.status='active'
       where lower(u.email)=lower($1)
       limit 1`,
      [email, organizationId],
    );
    if (["owner", "manager"].includes(String(target.rows[0]?.modules?.organizationRole || ""))) {
      return { status: 403, payload: { error: "Gerente nao pode alterar dono ou outro gerente." } };
    }
  }

  const client = await assertDb().connect();
  let user;
  try {
    await client.query("begin");
    const existing = await client.query("select * from public.central_users where lower(email)=lower($1) limit 1 for update", [email]);
    user = existing.rows[0];
    if (!user && !password) {
      await client.query("rollback");
      return { status: 400, payload: { error: "Informe uma senha inicial para o novo usuario." } };
    }
    if (user) {
      const passwordHash = password ? hashSecret(password) : user.password_hash;
      const updated = await client.query(
        `update public.central_users set display_name=$2, status='active', password_hash=$3 where id=$1 returning *`,
        [user.id, name, passwordHash],
      );
      user = updated.rows[0];
    } else {
      const created = await client.query(
        `insert into public.central_users (email, display_name, login_name, role, status, created_by, password_hash)
         values ($1,$2,$1,'client','active',$3,$4) returning *`,
        [email, name, actor.safe.id, hashSecret(password)],
      );
      user = created.rows[0];
    }
    const clinicGrant = organizationGrant("gestor_clinica", role, organizationId, delegatedOwnerAccess);
    await client.query(
      `insert into public.central_user_product_memberships (user_id, product_id, organization_id, access_level, modules, constraints)
       values ($1,$2,$3,$4,$5,$6)
       on conflict (user_id, product_id, organization_id) do update set access_level=excluded.access_level, modules=excluded.modules, constraints=excluded.constraints, status='active', updated_at=now()`,
      [user.id, clinicGrant.productId, organizationId, clinicGrant.accessLevel, clinicGrant.modules, clinicGrant.constraints],
    );
    const grants = [clinicGrant];
    if (role !== "seller") {
      const erpGrant = organizationGrant("paglog_one", role, organizationId, delegatedOwnerAccess);
      await client.query(
        `insert into public.central_user_product_memberships (user_id, product_id, organization_id, access_level, modules, constraints)
         values ($1,$2,$3,$4,$5,$6)
         on conflict (user_id, product_id, organization_id) do update set access_level=excluded.access_level, modules=excluded.modules, constraints=excluded.constraints, status='active', updated_at=now()`,
        [user.id, erpGrant.productId, organizationId, erpGrant.accessLevel, erpGrant.modules, erpGrant.constraints],
      );
      grants.push(erpGrant);
    } else {
      await client.query("update public.central_user_product_memberships set status='suspended' where user_id=$1 and product_id='paglog_one' and organization_id=$2", [user.id, organizationId]);
    }
    await client.query("commit");
    await writeAudit(actor.safe, "organization.user.save", "central_users", user.id, { organizationId, role, delegatedOwnerAccess, erpEnabled: role !== "seller" }, req);
    const reverseSync = await syncUserToPortals(actor.safe, user, grants, req);
    return { status: 200, payload: { data: { ...safeUser(user), organizationRole: role, delegatedOwnerAccess }, reverseSync } };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function routeApi(req, res, url) {
  try {
    if (url.pathname === "/api/health") {
      try {
        await ensureReady();
        return send(res, 200, { ok: true, error: null });
      } catch (error) {
        return send(res, errorStatus(error), { ok: false, error: publicErrorMessage(error) });
      }
    }
    await ensureReady();
    if (url.pathname === "/api/server/academy-seller-registration" && req.method === "POST") {
      const retryAfter = rateLimit(req, "academy-seller-registration", { limit: 120, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas requisicoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validAcademyRegistrationKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const result = await createAcademySellerRegistration(body, req);
      return send(res, result.status, result.payload);
    }
    const academyRegistrationRevoke = url.pathname.match(/^\/api\/server\/academy-seller-registration\/([^/]+)\/revoke$/);
    if (academyRegistrationRevoke && req.method === "PATCH") {
      if (!validAcademyRegistrationKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const result = await revokeAcademySellerRegistration(academyRegistrationRevoke[1], req);
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/users" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-users", { limit: 120, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas requisicoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const actorEmail = String(body.actorEmail || "").trim().toLowerCase();
      const foundActor = await query("select * from public.central_users where lower(email)=lower($1) limit 1", [actorEmail]);
      const actor = safeUser(foundActor.rows[0]);
      if (!actor) return send(res, 403, { error: "Ator central nao encontrado." });
      const result = await upsertReplicatedUser(actor, body, req);
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/users/invite" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-users-invite", { limit: 30, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas solicitacoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const actor = await organizationProductActor(body.actorUserId, body.organizationId, String(body.productId || ""));
      if (!actor) return send(res, 403, { error: "Ator sem permissao para convidar usuarios desta empresa." });
      const result = await issueUserInvitation(actor, body, req, "invite");
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/users/invite/resend" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-users-invite-resend", { limit: 20, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitos reenvios. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const actor = await organizationProductActor(body.actorUserId, body.organizationId, String(body.productId || ""));
      if (!actor) return send(res, 403, { error: "Ator sem permissao para reenviar convite desta empresa." });
      const result = await issueUserInvitation(actor, body, req, "invite");
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/users/password-reset" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-users-password-reset", { limit: 15, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas solicitacoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const actor = await organizationProductActor(body.actorUserId, body.organizationId, String(body.productId || ""));
      if (!actor) return send(res, 403, { error: "Ator sem permissao para redefinir senha desta empresa." });
      const result = await issueUserInvitation(actor, body, req, "reset");
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/authorize-product" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-authorize-product", { limit: 240, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas validacoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const result = await authorizeProductUser(String(body.userId || ""), String(body.productId || ""), String(body.organizationId || ""));
      if (!result) return send(res, 403, { error: "Usuario inativo ou produto nao liberado." });
      return send(res, 200, { data: result });
    }
    if (url.pathname === "/api/server/step-up/issue" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-step-up-issue", { limit: 15, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas tentativas. Tente novamente mais tarde." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const result = await issueStepUp(body, req);
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/step-up/validate" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-step-up-validate", { limit: 60, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas validacoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const result = await validateStepUp(body, req);
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/user-grants" && req.method === "POST") {
      const retryAfter = rateLimit(req, "server-user-grants", { limit: 60, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas solicitacoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!validCentralApiKey(req)) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const actor = await query("select * from public.central_users where id=$1 and status='active' limit 1", [String(body.actorUserId || "")]);
      if (actor.rows[0]?.role !== "master") return send(res, 403, { error: "Somente master Yatta pode administrar grants de plataforma." });
      const productId = String(body.productId || "");
      const userId = String(body.userId || "");
      if (!userId || !["cofre", "paglog_one", "disparador_freemobi"].includes(productId)) return send(res, 400, { error: "Grant de plataforma invalido." });
      if (body.enabled === false) {
        await query("delete from public.central_user_products where user_id=$1 and product_id=$2", [userId, productId]);
        const revocation = await syncProductRevocation(safeUser(actor.rows[0]), userId, productId, "", req);
        await writeAudit(safeUser(actor.rows[0]), "platform.user_grant_saved", "central_users", userId, { productId, enabled: false, revocation }, req);
        return send(res, 200, { ok: true, revocation });
      } else {
        const level = ["read", "write", "admin"].includes(String(body.accessLevel)) ? String(body.accessLevel) : "read";
        await query(
          `insert into public.central_user_products (user_id, product_id, access_level, modules, constraints)
           values ($1,$2,$3,$4,$5)
           on conflict (user_id, product_id) do update set access_level=excluded.access_level, modules=excluded.modules, constraints=excluded.constraints, updated_at=now()`,
          [userId, productId, level, objectValue(body.modules), objectValue(body.constraints)],
        );
      }
      await writeAudit(safeUser(actor.rows[0]), "platform.user_grant_saved", "central_users", userId, { productId, enabled: body.enabled !== false }, req);
      return send(res, 200, { ok: true });
    }
    if (url.pathname === "/api/invitations/redeem" && req.method === "POST") {
      const retryAfter = rateLimit(req, "invitation-redeem", { limit: 10, windowMs: 15 * 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas tentativas. Tente novamente mais tarde." }, { "retry-after": String(retryAfter) });
      const body = await readJson(req);
      const result = await redeemInvitation(body, req);
      return send(res, result.status, result.payload);
    }
    if (url.pathname === "/api/server/organization-users" && req.method === "POST") {
      const retryAfter = rateLimit(req, "organization-users", { limit: 120, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas requisicoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const organizationId = String(body.organizationId || "").trim();
      const actor = await organizationActor(String(body.actorUserId || ""), organizationId);
      if (!actor) return send(res, 403, { error: "Ator sem acesso a esta empresa." });
      if (body.action === "list") return send(res, 200, { data: await listOrganizationUsers(organizationId), actorRole: actor.role });
      if (body.action === "save") {
        const result = await saveOrganizationUser(actor, body, req);
        return send(res, result.status, result.payload);
      }
      return send(res, 400, { error: "Acao invalida." });
    }
    if (url.pathname === "/api/sso/password-login" && req.method === "POST") {
      const retryAfter = rateLimit(req, "sso-password-login", { limit: 80, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas tentativas de login. Aguarde antes de tentar novamente." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const productId = String(body.productId || "");
      const identifier = String(body.identifier || body.login || body.email || "").trim();
      const password = String(body.password || "");
      const blockKey = loginFailureKey(identifier);
      const blockedFor = emailLoginBlock(blockKey);
      if (blockedFor) return send(res, 423, { error: "Usuario temporariamente bloqueado por excesso de falhas de login." }, { "retry-after": String(blockedFor) });
      const user = await findCentralUserByIdentifier(identifier);
      if (!user || user.status !== "active" || !verifySecret(password, user.password_hash)) {
        registerLoginFailure(blockKey);
        await writeAudit(null, "auth.transparent_login_failed", "central_products", productId || null, { identifier, productId }, req);
        return send(res, 401, { error: "Usuario ou senha invalido." });
      }
      if (isMfaRequiredForLogin() && ["master", "admin"].includes(user.role) && user.mfa_enabled_at && !verifyTotp(user.mfa_secret, body.totp)) {
        await writeAudit(safeUser(user), "auth.transparent_mfa_required", "central_products", productId || null, { identifier, productId }, req);
        return send(res, 403, { error: "Informe o codigo MFA para continuar.", mfaRequired: true });
      }
      const authorization = await authorizeProductUser(user.id, productId, String(body.organizationId || ""));
      const productInfo = await query("select * from public.central_products where id=$1 and status='active' limit 1", [productId]);
      const product = productInfo.rows[0];
      if (!product || !authorization) return send(res, 403, { error: "Produto nao liberado para este usuario." });
      const rawToken = randomBytes(28).toString("base64url");
      const expiresAt = new Date(Date.now() + ssoMinutes * 60 * 1000).toISOString();
      const metadata = { ...authorization.metadata, transparent: true };
      await query(
        `insert into public.central_sso_tokens (user_id, product_id, token_hash, expires_at, metadata) values ($1,$2,$3,$4,$5)`,
        [user.id, productId, tokenHash(rawToken), expiresAt, metadata],
      );
      clearLoginFailures(blockKey);
      await writeAudit(safeUser(user), "sso.transparent_issue_token", "central_products", productId, { productId }, req);
      const separator = product.url.includes("?") ? "&" : "?";
      return send(res, 200, { token: rawToken, expiresAt, targetUrl: `${product.url}${separator}sso_token=${encodeURIComponent(rawToken)}`, user: safeUser(user), productId, metadata });
    }
    if (url.pathname === "/api/sso/service-token" && req.method === "POST") {
      const retryAfter = rateLimit(req, "sso-service-token", { limit: 120, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas emissoes de SSO. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });

      const body = await readJson(req);
      const sourceProductId = String(body.sourceProductId || "");
      const productId = String(body.productId || "");
      const userId = String(body.userId || "");

      // The CRM bridge can create a one-time handoff only for the same active
      // user and only towards Academy. This avoids a generic service-side
      // impersonation endpoint.
      if (sourceProductId !== "disparador_freemobi" || productId !== "yatta_academy" || !userId) {
        return send(res, 403, { error: "Fluxo SSO nao permitido." });
      }

      const academyAuthorization = await authorizeProductUser(userId, productId);
      // The caller is the trusted CRM bridge and has already validated the
      // active local CRM session. The central grant that remains mandatory
      // here is the target product grant; CRM memberships can be tenant-only
      // and therefore have no platform-level authorization row.
      if (!academyAuthorization) {
        return send(res, 403, { error: "Produto nao liberado para este usuario." });
      }

      const rawToken = randomBytes(28).toString("base64url");
      const expiresAt = new Date(Date.now() + ssoMinutes * 60 * 1000).toISOString();
      await query(
        `insert into public.central_sso_tokens (user_id, product_id, token_hash, expires_at, metadata) values ($1,$2,$3,$4,$5)`,
        [userId, productId, tokenHash(rawToken), expiresAt, { ...academyAuthorization.metadata, sourceProductId }],
      );
      await writeAudit(academyAuthorization.user, "sso.service_issue_token", "central_products", productId, { productId, sourceProductId }, req);
      const academyUrl = (process.env.YATTA_ACADEMY_URL || "https://academy.yattatecnologia.com").replace(/\/$/, "");
      return send(res, 200, {
        expiresAt,
        targetUrl: `${academyUrl}/auth/sso?sso_token=${encodeURIComponent(rawToken)}&return_to=${encodeURIComponent("/app/dashboard")}`,
      });
    }
    if (url.pathname === "/api/sso/authorize" && req.method === "POST") {
      const retryAfter = rateLimit(req, "sso-authorize", { limit: 180, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas validacoes. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const sourceProductId = String(body.sourceProductId || "");
      const productId = String(body.productId || "");
      const userId = String(body.userId || "");
      // This is deliberately not a general impersonation API.  It is limited
      // to the internal CRM -> Cofre permission decision and returns no token
      // or user profile beyond the grant metadata.
      if (sourceProductId !== "disparador_freemobi" || productId !== "cofre" || !userId) {
        return send(res, 403, { error: "Fluxo de autorizacao nao permitido." });
      }
      const authorization = await authorizeProductUser(userId, productId);
      if (!authorization) return send(res, 403, { error: "Produto nao liberado para este usuario." });
      await writeAudit(authorization.user, "sso.service_authorized", "central_products", productId, { productId, sourceProductId }, req);
      return send(res, 200, { ok: true, productId, metadata: authorization.metadata });
    }
    if (url.pathname === "/api/auth/login" && req.method === "POST") {
      const retryAfter = rateLimit(req, "login", { limit: 8, windowMs: 15 * 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas tentativas de login. Aguarde antes de tentar novamente." }, { "retry-after": String(retryAfter) });
      const body = await readJson(req);
      const identifier = String(body.identifier || body.login || body.email || "").trim();
      const password = String(body.password || "");
      const blockKey = loginFailureKey(identifier);
      const blockedFor = emailLoginBlock(blockKey);
      if (blockedFor) return send(res, 423, { error: "Usuario temporariamente bloqueado por excesso de falhas de login." }, { "retry-after": String(blockedFor) });
      const user = await findCentralUserByIdentifier(identifier);
      if (!user || user.status !== "active") {
        registerLoginFailure(blockKey);
        await writeAudit(null, "auth.login_failed", "central_users", null, { identifier }, req);
        return send(res, 401, { error: "Usuario ou senha invalido." });
      }
      const identity = await authenticateProgressiveIdentity(user, password);
      if (!identity.ok) {
        registerLoginFailure(blockKey);
        await writeAudit(safeUser(user), "auth.login_failed", "central_users", user.id, { source: identity.source }, req);
        return send(res, 401, { error: "Usuario ou senha invalido." });
      }
      if (isMfaRequiredForLogin() && ["master", "admin"].includes(user.role) && user.mfa_enabled_at && !verifyTotp(user.mfa_secret, body.totp)) {
        await writeAudit(safeUser(user), "auth.mfa_required", "central_users", user.id, { identifier }, req);
        return send(res, 403, { error: "Informe o codigo MFA para continuar.", mfaRequired: true });
      }
      const rawToken = randomBytes(32).toString("base64url");
      const expiresAt = new Date(Date.now() + sessionHours * 60 * 60 * 1000).toISOString();
      await query(
        `insert into public.central_sessions (user_id, token_hash, expires_at, user_agent, ip_address) values ($1,$2,$3,$4,$5)`,
        [user.id, tokenHash(rawToken), expiresAt, req.headers["user-agent"] || null, req.headers["x-forwarded-for"] || req.socket.remoteAddress || null],
      );
      await query("update public.central_users set last_login_at=now() where id=$1", [user.id]);
      clearLoginFailures(blockKey);
      await writeAudit(safeUser(user), "auth.login", "central_users", user.id, { source: identity.source, ...(identity.migrated ? { supabaseMigrated: true } : {}), ...(identity.reason ? { migrationState: identity.reason } : {}) }, req);
      return send(res, 200, { ...(body.compatToken ? { token: rawToken } : {}), expiresAt, user: safeUser(user), products: await getUserProducts(user.id) }, { "set-cookie": cookieHeader(sessionCookieName, rawToken, req) });
    }
    if (url.pathname === "/api/sso/validate" && req.method === "POST") {
      const retryAfter = rateLimit(req, "sso-validate", { limit: 180, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas validacoes SSO. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const productId = String(body.productId || "");
      const rawToken = String(body.token || "");
      const found = await query(
        `select t.id as token_id, t.metadata, t.expires_at, u.id, u.email, u.display_name, u.phone, u.document, u.role, u.status, u.immutable, u.reseller_id, u.created_at, u.updated_at, u.last_login_at
         from public.central_sso_tokens t join public.central_users u on u.id=t.user_id
         where t.token_hash=$1 and t.product_id=$2 and t.used_at is null and t.expires_at > now() limit 1`,
        [tokenHash(rawToken), productId],
      );
      const row = found.rows[0];
      if (!row) return send(res, 401, { error: "Token invalido ou expirado." });
      await query("update public.central_sso_tokens set used_at=now() where id=$1", [row.token_id]);
      const payload = { user: safeUser(row), productId, metadata: row.metadata || {} };
      if (body.issueSession === true && productId === "yatta_academy") {
        const sessionToken = randomBytes(32).toString("base64url");
        const sessionExpiresAt = new Date(Date.now() + sessionHours * 60 * 60 * 1000).toISOString();
        await query(
          `insert into public.central_sessions (user_id, token_hash, expires_at, user_agent, ip_address) values ($1,$2,$3,$4,$5)`,
          [row.id, tokenHash(sessionToken), sessionExpiresAt, req.headers["user-agent"] || null, req.headers["x-forwarded-for"] || req.socket.remoteAddress || null],
        );
        await writeAudit(safeUser(row), "sso.session_exchanged", "central_products", productId, { productId }, req);
        payload.sessionToken = sessionToken;
        payload.sessionExpiresAt = sessionExpiresAt;
      }
      return send(res, 200, payload);
    }
    const auth = await authenticateRequest(req);
    if (!auth) return send(res, 401, { error: "Sessao invalida ou expirada." });
    if (!validCsrf(req, auth)) return send(res, 403, { error: "Token CSRF invalido ou ausente." });
    if (url.pathname === "/api/me" && req.method === "GET") return send(res, 200, { user: auth.safe, products: auth.products, support: auth.support });
    if (url.pathname === "/api/me/cpf" && req.method === "POST") {
      const body = await readJson(req);
      const cpf = normalizeDocumentDigits(body.cpf).slice(0, 11);
      const currentPassword = String(body.currentPassword || "");
      if (!isValidCpf(cpf)) return send(res, 400, { error: "Informe um CPF valido." });
      const client = await assertDb().connect();
      try {
        await client.query("begin");
        const found = await client.query("select * from public.central_users where id=$1 for update", [auth.safe.id]);
        const user = found.rows[0];
        if (!user || !verifySecret(currentPassword, user.password_hash)) {
          await client.query("rollback");
          return send(res, 401, { error: "Senha atual invalida." });
        }
        if (normalizeDocumentDigits(user.cpf)) {
          await client.query("rollback");
          return send(res, 409, { error: "Este acesso ja possui CPF cadastrado. Solicite revisao ao administrador para qualquer alteracao." });
        }
        const duplicate = await client.query(
          "select id from public.central_users where id<>$1 and regexp_replace(coalesce(cpf, ''), '\\D', '', 'g')=$2 limit 1",
          [user.id, cpf],
        );
        if (duplicate.rows[0]) {
          await client.query("rollback");
          return send(res, 409, { error: "Este CPF ja esta vinculado a outra identidade EVA." });
        }
        const updated = await client.query(
          "update public.central_users set cpf=$2, document=case when nullif(document, '') is null then $2 else document end, updated_at=now() where id=$1 returning *",
          [user.id, cpf],
        );
        await client.query("commit");
        await writeAudit(safeUser(updated.rows[0]), "identity.cpf_self_registered", "central_users", user.id, {}, req);
        return send(res, 200, { data: safeUser(updated.rows[0]) });
      } catch (error) {
        await client.query("rollback").catch(() => {});
        throw error;
      } finally {
        client.release();
      }
    }
    if (url.pathname === "/api/csrf" && req.method === "GET") return send(res, 200, { token: csrfToken(auth.token) });
    if (url.pathname === "/api/auth/logout" && req.method === "POST") {
      await query("update public.central_sessions set revoked_at=now() where token_hash=$1", [tokenHash(auth.token)]);
      await writeAudit(auth.safe, "auth.logout", "central_sessions", null, {}, req);
      return send(res, 200, { ok: true }, { "set-cookie": clearCookieHeader(sessionCookieName, req) });
    }
    if (url.pathname === "/api/sessions" && req.method === "GET") {
      const isAdmin = ["master", "admin"].includes(auth.safe.role);
      const result = isAdmin
        ? await query(
          `select s.id, s.user_id, u.email, u.display_name, u.role, s.user_agent, s.ip_address, s.created_at, s.last_seen_at, s.expires_at, s.revoked_at
           from public.central_sessions s join public.central_users u on u.id=s.user_id
           where s.revoked_at is null and s.expires_at > now()
           order by s.last_seen_at desc limit 200`,
        )
        : await query(
          `select s.id, s.user_id, u.email, u.display_name, u.role, s.user_agent, s.ip_address, s.created_at, s.last_seen_at, s.expires_at, s.revoked_at
           from public.central_sessions s join public.central_users u on u.id=s.user_id
           where s.user_id=$1 and s.revoked_at is null and s.expires_at > now()
           order by s.last_seen_at desc limit 50`,
          [auth.safe.id],
        );
      return send(res, 200, { data: result.rows.map((row) => ({ ...row, current: row.id === auth.sessionId })) });
    }
    if (url.pathname === "/api/sessions/revoke-others" && req.method === "POST") {
      const result = await query(
        "update public.central_sessions set revoked_at=now() where user_id=$1 and id<>$2 and revoked_at is null returning id",
        [auth.safe.id, auth.sessionId],
      );
      await writeAudit(auth.safe, "session.revoke_others", "central_sessions", auth.safe.id, { count: result.rowCount }, req);
      return send(res, 200, { ok: true, revoked: result.rowCount });
    }
    if (url.pathname === "/api/mfa/setup" && req.method === "POST") {
      if (!["master", "admin"].includes(auth.safe.role)) return send(res, 403, { error: "MFA disponivel para master e admin." });
      const secret = generateTotpSecret();
      await query("update public.central_users set mfa_secret=$1, mfa_enabled_at=null where id=$2", [secret, auth.safe.id]);
      await writeAudit(auth.safe, "auth.mfa_setup_started", "central_users", auth.safe.id, {}, req);
      const issuer = encodeURIComponent("Yatta GestorUsuarios");
      const label = encodeURIComponent(`${auth.safe.email}`);
      return send(res, 200, { secret, otpauthUrl: `otpauth://totp/${issuer}:${label}?secret=${secret}&issuer=${issuer}&digits=6&period=30` });
    }
    if (url.pathname === "/api/mfa/enable" && req.method === "POST") {
      if (!["master", "admin"].includes(auth.safe.role)) return send(res, 403, { error: "MFA disponivel para master e admin." });
      const body = await readJson(req);
      const found = await query("select mfa_secret from public.central_users where id=$1", [auth.safe.id]);
      const secret = found.rows[0]?.mfa_secret;
      if (!verifyTotp(secret, body.code)) return send(res, 400, { error: "Codigo MFA invalido." });
      await query("update public.central_users set mfa_enabled_at=now() where id=$1", [auth.safe.id]);
      await writeAudit(auth.safe, "auth.mfa_enabled", "central_users", auth.safe.id, {}, req);
      return send(res, 200, { ok: true });
    }
    if (url.pathname === "/api/mfa/disable" && req.method === "POST") {
      if (!["master", "admin"].includes(auth.safe.role)) return send(res, 403, { error: "MFA disponivel para master e admin." });
      const body = await readJson(req);
      const found = await query("select mfa_secret from public.central_users where id=$1", [auth.safe.id]);
      const secret = found.rows[0]?.mfa_secret;
      if (!verifyTotp(secret, body.code)) return send(res, 400, { error: "Codigo MFA invalido." });
      await query("update public.central_users set mfa_secret=null, mfa_enabled_at=null where id=$1", [auth.safe.id]);
      await writeAudit(auth.safe, "auth.mfa_disabled", "central_users", auth.safe.id, {}, req);
      return send(res, 200, { ok: true });
    }
    if (url.pathname === "/api/products" && req.method === "GET") {
      const result = await query("select * from public.central_products order by name");
      return send(res, 200, { data: result.rows });
    }
    if (url.pathname === "/api/integrations" && req.method === "GET") {
      if (!["master", "admin"].includes(auth.safe.role)) return send(res, 403, { error: "Somente administradores veem integracoes." });
      const result = await query("select * from public.central_products order by name");
      const data = await Promise.all(result.rows.map(async (product) => ({
        id: product.id,
        name: product.name,
        description: product.description,
        url: product.url,
        status: product.status,
        icon: product.icon,
        endpoints: integrationDocs(product.id),
        health: await checkIntegrationHealth(product),
      })));
      return send(res, 200, { data });
    }
    if (url.pathname === "/api/support/accounts" && req.method === "GET") {
      if (auth.safe.role !== "master" || auth.support) return send(res, 403, { error: "Somente a conta Master inicia suporte." });
      const accounts = await query("select * from public.central_users where status='active' and id<>$1 order by display_name", [auth.safe.id]);
      return send(res, 200, { data: accounts.rows.map(safeUser) });
    }
    if (url.pathname === "/api/support/start" && req.method === "POST") {
      if (auth.safe.role !== "master" || auth.support) return send(res, 403, { error: "Somente a conta Master inicia suporte." });
      const body = await readJson(req);
      const target = (await query("select * from public.central_users where id=$1 and status='active' limit 1", [String(body.userId || "")])).rows[0];
      if (!target || !verifySecret(String(body.password || ""), auth.user.password_hash)) return send(res, 401, { error: "Confirmação de segurança inválida." });
      if (auth.user.mfa_enabled_at && !verifyTotp(auth.user.mfa_secret, body.totp)) return send(res, 403, { error: "Informe o código MFA da conta Master." });
      const rawToken = randomBytes(32).toString("base64url");
      const expiresAt = new Date(Date.now() + Math.min(sessionHours, 2) * 60 * 60 * 1000).toISOString();
      await query("insert into public.central_sessions (user_id, token_hash, expires_at, user_agent, ip_address, support_actor_user_id) values ($1,$2,$3,$4,$5,$6)", [target.id, tokenHash(rawToken), expiresAt, req.headers["user-agent"] || null, req.headers["x-forwarded-for"] || req.socket.remoteAddress || null, auth.safe.id]);
      await writeAudit(auth.safe, "support.session_started", "central_users", target.id, { targetRole: target.role, expiresAt }, req);
      return send(res, 200, { expiresAt, user: safeUser(target), support: { actorId: auth.safe.id, actorName: auth.safe.name } }, { "set-cookie": cookieHeader(sessionCookieName, rawToken, req, 2 * 60 * 60) });
    }
    if (url.pathname === "/api/support/end" && req.method === "POST") {
      if (!auth.support) return send(res, 400, { error: "Não há sessão de suporte ativa." });
      await query("update public.central_sessions set revoked_at=now() where id=$1", [auth.sessionId]);
      await writeAudit({ id: auth.support.actorId, name: auth.support.actorName }, "support.session_ended", "central_users", auth.safe.id, {}, req);
      return send(res, 200, { ok: true }, { "set-cookie": clearCookieHeader(sessionCookieName, req) });
    }
    if (url.pathname === "/api/users" && req.method === "GET") {
      if (!canManageUsers(auth.safe)) return send(res, 403, { error: "Sem permissao para administrar usuarios." });
      return send(res, 200, { data: await listUsers(auth.safe) });
    }
    if (url.pathname === "/api/users" && req.method === "POST") {
      const retryAfter = rateLimit(req, "users-create", { limit: 60, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas criacoes de usuario. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      if (!canManageUsers(auth.safe)) return send(res, 403, { error: "Sem permissao para criar usuarios." });
      const body = await readJson(req);
      const email = String(body.email || "").trim().toLowerCase();
      const name = String(body.name || "").trim();
      const password = String(body.password || "");
      const role = String(body.role || "seller");
      const cpf = normalizeDocumentDigits(body.cpf).slice(0, 11) || null;
      const cnpj = normalizeDocumentDigits(body.cnpj || body.document).slice(0, 14) || null;
      const loginName = String(body.loginName || email).trim().toLowerCase();
      if (!email || !name || !password) return send(res, 400, { error: "Informe nome, email e senha inicial." });
      if (!cpf || !isValidCpf(cpf)) return send(res, 400, { error: "Informe um CPF valido para a identidade central." });
      const passwordError = passwordPolicyError(password);
      if (passwordError) return send(res, 400, { error: passwordError });
      if (!canCreateRole(auth.safe, role)) return send(res, 403, { error: "Seu perfil nao pode criar esse tipo de usuario." });
      if (await hasCpfConflict(cpf)) return send(res, 409, { error: "Este CPF ja esta vinculado a outra identidade EVA." });
      const created = await query(
        `insert into public.central_users (email, display_name, phone, document, cpf, cnpj, login_name, role, status, reseller_id, created_by, password_hash)
         values ($1,$2,$3,$4,$5,$6,$7,$8,'active',$9,$10,$11) returning *`,
        [email, name, body.phone || null, body.document || cnpj || cpf || null, cpf, cnpj, loginName, role, auth.safe.role === "reseller" ? auth.safe.id : body.resellerId || null, auth.safe.id, hashSecret(password)],
      );
      const user = created.rows[0];
      const productGrants = normalizedProductGrants(body.products);
      await saveProductGrants(user.id, productGrants);
      await writeAudit(auth.safe, "user.create", "central_users", user.id, { email, role, products: productGrants }, req);
      const reverseSync = await syncUserToPortals(auth.safe, user, productGrants, req);
      return send(res, 201, { data: { ...safeUser(user), products: productGrants }, reverseSync });
    }
    const userMatch = url.pathname.match(/^\/api\/users\/([^/]+)$/);
    if (userMatch && req.method === "PATCH") {
      if (!canManageUsers(auth.safe)) return send(res, 403, { error: "Sem permissao para alterar usuarios." });
      const targetId = userMatch[1];
      const body = await readJson(req);
      const found = await query("select * from public.central_users where id=$1", [targetId]);
      const target = found.rows[0];
      if (!target) return send(res, 404, { error: "Usuario nao encontrado." });
      if (!canAccessTargetUser(auth.safe, target)) return send(res, 403, { error: "Sem permissao para alterar este usuario." });
      if (target.immutable && auth.safe.email !== masterEmail) return send(res, 403, { error: "Usuario master principal nao pode ser alterado por outro usuario." });
      if (Object.hasOwn(body, "status") && auth.safe.role !== "master") return send(res, 403, { error: "Somente o usuario master pode ativar ou desativar usuarios." });
      if (target.immutable && body.status === "suspended") return send(res, 403, { error: "Usuario master principal nao pode ser pausado." });
      const nextRole = body.role ? String(body.role) : target.role;
      if (!canCreateRole(auth.safe, nextRole)) return send(res, 403, { error: "Seu perfil nao pode atribuir esse papel." });
      if (body.password) {
        const passwordError = passwordPolicyError(String(body.password));
        if (passwordError) return send(res, 400, { error: passwordError });
      }
      const passwordHash = body.password ? hashSecret(String(body.password)) : target.password_hash;
      const cpf = Object.hasOwn(body, "cpf") ? normalizeDocumentDigits(body.cpf).slice(0, 11) || null : target.cpf;
      const cnpj = Object.hasOwn(body, "cnpj") || Object.hasOwn(body, "document") ? normalizeDocumentDigits(body.cnpj || body.document).slice(0, 14) || null : target.cnpj;
      const loginName = Object.hasOwn(body, "loginName") ? String(body.loginName || "").trim().toLowerCase() || null : target.login_name;
      if (Object.hasOwn(body, "cpf") && (!cpf || !isValidCpf(cpf))) {
        return send(res, 400, { error: "Informe um CPF valido para a identidade central." });
      }
      if (cpf && await hasCpfConflict(cpf, targetId)) {
        return send(res, 409, { error: "Este CPF ja esta vinculado a outra identidade EVA." });
      }
      const updated = await query(
        `update public.central_users set display_name=$2, phone=$3, document=$4, cpf=$5, cnpj=$6, login_name=$7, role=$8, status=$9, password_hash=$10 where id=$1 returning *`,
        [targetId, body.name ? String(body.name) : target.display_name, body.phone ?? target.phone, body.document ?? target.document, cpf, cnpj, loginName, nextRole, ["active", "suspended"].includes(body.status) ? body.status : target.status, passwordHash],
      );
      if (Array.isArray(body.products)) await saveProductGrants(targetId, body.products);
      await writeAudit(auth.safe, "user.update", "central_users", targetId, { role: nextRole, status: body.status, productsChanged: Array.isArray(body.products) }, req);
      const reverseSync = Array.isArray(body.products) ? await syncUserToPortals(auth.safe, updated.rows[0], body.products, req) : { skipped: true };
      return send(res, 200, { data: safeUser(updated.rows[0]), reverseSync });
    }
    const userSyncMatch = url.pathname.match(/^\/api\/users\/([^/]+)\/sync$/);
    if (userSyncMatch && req.method === "POST") {
      if (!canManageUsers(auth.safe)) return send(res, 403, { error: "Sem permissao para sincronizar usuarios." });
      const targetId = userSyncMatch[1];
      const found = await query("select * from public.central_users where id=$1", [targetId]);
      const target = found.rows[0];
      if (!target) return send(res, 404, { error: "Usuario nao encontrado." });
      if (!canAccessTargetUser(auth.safe, target)) return send(res, 403, { error: "Sem permissao para sincronizar este usuario." });
      const grants = await query("select product_id as \"productId\", access_level as \"accessLevel\", modules, constraints from public.central_user_products where user_id=$1", [targetId]);
      const reverseSync = await syncUserToPortals(auth.safe, target, grants.rows, req);
      return send(res, reverseSync?.ok || reverseSync?.skipped ? 200 : 502, { ok: Boolean(reverseSync?.ok), reverseSync });
    }
    const userSessionRevokeMatch = url.pathname.match(/^\/api\/users\/([^/]+)\/sessions\/revoke$/);
    if (userSessionRevokeMatch && req.method === "POST") {
      if (!["master", "admin"].includes(auth.safe.role)) return send(res, 403, { error: "Somente administradores revogam sessoes de usuarios." });
      const targetId = userSessionRevokeMatch[1];
      const result = await query("update public.central_sessions set revoked_at=now() where user_id=$1 and revoked_at is null returning id", [targetId]);
      await writeAudit(auth.safe, "session.revoke_user", "central_users", targetId, { count: result.rowCount }, req);
      return send(res, 200, { ok: true, revoked: result.rowCount });
    }
    if (url.pathname === "/api/audit" && req.method === "GET") {
      if (!["master", "admin"].includes(auth.safe.role)) return send(res, 403, { error: "Somente administradores veem auditoria." });
      const result = await query("select * from public.central_audit_logs order by created_at desc limit 120");
      return send(res, 200, { data: result.rows });
    }
    if (url.pathname === "/api/sso/token" && req.method === "POST") {
      const retryAfter = rateLimit(req, "sso-token", { limit: 120, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas emissoes de SSO. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const body = await readJson(req);
      const productId = String(body.productId || "");
      const product = auth.products.find((item) => item.id === productId);
      if (!product) return send(res, 403, { error: "Produto nao liberado para este usuario." });
      const rawToken = randomBytes(28).toString("base64url");
      const expiresAt = new Date(Date.now() + ssoMinutes * 60 * 1000).toISOString();
      await query(
        `insert into public.central_sso_tokens (user_id, product_id, token_hash, expires_at, metadata) values ($1,$2,$3,$4,$5)`,
        [auth.safe.id, productId, tokenHash(rawToken), expiresAt, ssoMetadata(auth.safe, product)],
      );
      await writeAudit(auth.safe, "sso.issue_token", "central_products", productId, { productId }, req);
      const separator = product.url.includes("?") ? "&" : "?";
      return send(res, 200, { token: rawToken, expiresAt, targetUrl: `${product.url}${separator}sso_token=${encodeURIComponent(rawToken)}` });
    }
    if (url.pathname === "/api/sso/validate" && req.method === "POST") {
      const retryAfter = rateLimit(req, "sso-validate-auth", { limit: 180, windowMs: 60000 });
      if (retryAfter) return send(res, 429, { error: "Muitas validacoes SSO. Tente novamente em instantes." }, { "retry-after": String(retryAfter) });
      const apiKey = req.headers["x-central-api-key"] || "";
      if (!process.env.CENTRAL_API_KEY || apiKey !== process.env.CENTRAL_API_KEY) return send(res, 401, { error: "Chave servidor invalida." });
      const body = await readJson(req);
      const productId = String(body.productId || "");
      const rawToken = String(body.token || "");
      const found = await query(
        `select t.id as token_id, t.metadata, t.expires_at, u.id, u.email, u.display_name, u.phone, u.document, u.role, u.status, u.immutable, u.reseller_id, u.created_at, u.updated_at, u.last_login_at
         from public.central_sso_tokens t join public.central_users u on u.id=t.user_id
         where t.token_hash=$1 and t.product_id=$2 and t.used_at is null and t.expires_at > now() limit 1`,
        [tokenHash(rawToken), productId],
      );
      const row = found.rows[0];
      if (!row) return send(res, 401, { error: "Token invalido ou expirado." });
      await query("update public.central_sso_tokens set used_at=now() where id=$1", [row.token_id]);
      return send(res, 200, { user: safeUser(row), productId, metadata: row.metadata || {} });
    }
    return send(res, 404, { error: "Rota nao encontrada." });
  } catch (error) {
    return send(res, errorStatus(error), { error: publicErrorMessage(error) });
  }
}
const mimeTypes = { ".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8", ".js": "application/javascript; charset=utf-8", ".json": "application/json; charset=utf-8", ".svg": "image/svg+xml" };
async function serveStatic(req, res, url) {
  const requested = url.pathname === "/" ? "/index.html" : url.pathname;
  const safePath = normalize(join(publicDir, requested));
  if (!safePath.startsWith(publicDir)) { res.writeHead(403, securityHeaders()); res.end("Forbidden"); return; }
  try {
    const file = await readFile(safePath);
    res.writeHead(200, securityHeaders({ "content-type": mimeTypes[extname(safePath)] || "application/octet-stream" }));
    res.end(file);
  } catch {
    const file = await readFile(join(publicDir, "index.html"));
    res.writeHead(200, securityHeaders({ "content-type": "text/html; charset=utf-8" }));
    res.end(file);
  }
}
export function createAppServer() {
  return createServer((req, res) => {
  const host = req.headers.host || `localhost:${port}`;
  const url = new URL(req.url || "/", `http://${host}`);
  if (url.pathname === publicBasePath || url.pathname.startsWith(`${publicBasePath}/`)) {
    url.pathname = url.pathname.slice(publicBasePath.length) || "/";
  }
  if (url.pathname.startsWith("/api/")) return routeApi(req, res, url);
  return serveStatic(req, res, url);
  });
}

export function configureTestDependencies(overrides = {}) {
  if (process.env.NODE_ENV !== "test") throw new Error("Test dependencies are only available in NODE_ENV=test.");
  testDependencies.query = overrides.query || null;
  testDependencies.requireAuth = overrides.requireAuth || null;
  testDependencies.syncUserToPortals = overrides.syncUserToPortals || null;
}

const isMainModule = process.argv[1] && normalize(fileURLToPath(import.meta.url)) === normalize(process.argv[1]);
if (isMainModule) {
  startSetup();
  createAppServer().listen(port, () => console.log(`[GestorUsuarios] online na porta ${port}`));
}
