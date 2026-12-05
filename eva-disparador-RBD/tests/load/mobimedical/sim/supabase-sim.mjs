// Supabase simulado para medir só o BFF do portal (src/lib/patient-auth-server.ts).
//
// Responde às chamadas que o BFF faz no login por PIN, na sessão, no proxy de
// RPC e na página de planos, com uma latência fixa por chamada
// (SIM_LATENCY_MS) que imita a distância até o banco:
//   ~200 ms = VPS na França -> Supabase sa-east-1 (medido em 23/10/2026)
//   ~5 ms   = app e banco na mesma região
// Nada aqui fala com provedor real (WhatsApp, Asaas, Auth). Sem dependências.
//
//   SIM_LATENCY_MS=200 PORT=8080 node supabase-sim.mjs
// Com SIM_TLS_CERT/SIM_TLS_KEY sobe em https (o SSR da Eva exige URL https).

import { createServer as createHttp } from "node:http";
import { createServer as createHttps } from "node:https";
import { readFileSync } from "node:fs";
import { createHash, randomUUID } from "node:crypto";

const LATENCY = Number(process.env.SIM_LATENCY_MS ?? 0);
const PORT = Number(process.env.PORT ?? 8080);
const sessions = new Map(); // device token_hash -> { ciphertext, user_id, native_session_id }
const counters = new Map();
const phones = new Map(); // phone -> user_id (do pin_login)
const logins = new Map(); // login_id -> user_id

const PLANS = [
  ["INDIVIDUAL", 3990, 1],
  ["DUAL", 5990, 2],
  ["FAMILY", 8990, 3],
  ["COMPANY_1", 3990, 1],
  ["COMPANY_2", 7980, 2],
  ["COMPANY_3", 11970, 3],
  ["COMPANY_4", 15960, 4],
].map(([planCode, amountCents, totalLives]) => ({ planCode, amountCents, totalLives }));

const b64url = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const userIdFromCpf = (cpf) => {
  const h = createHash("sha256").update(`carga-sim:${cpf}`).digest("hex");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-8${h.slice(17, 20)}-${h.slice(20, 32)}`;
};
// O BFF só lê o payload (session_id); a assinatura não é conferida por ele.
const jwt = (sub, sessionId) =>
  `${b64url({ alg: "HS256", typ: "JWT" })}.${b64url({
    sub,
    role: "authenticated",
    session_id: sessionId,
    exp: Math.floor(Date.now() / 1000) + 3600,
  })}.sim`;
const subOf = (authorization = "") => {
  try {
    return JSON.parse(Buffer.from(authorization.split(" ")[1].split(".")[1], "base64url")).sub;
  } catch {
    return null;
  }
};

function authCommand(action, p) {
  switch (action) {
    case "pin_login": {
      const userId = userIdFromCpf(p.identifier);
      const loginId = randomUUID();
      const phone = `+55419${p.identifier.slice(-8)}`;
      phones.set(phone, userId);
      logins.set(loginId, userId);
      return {
        mode: "session",
        user_id: userId,
        login_id: loginId,
        lease: randomUUID(),
        phone,
        credential_version: 1,
      };
    }
    case "pin_login_complete":
    case "verify_complete": {
      sessions.set(p.device_hash, {
        ciphertext: p.ciphertext,
        native_session_id: p.native_session_id,
        user_id: p.user_id ?? logins.get(p.login_id) ?? null,
      });
      return { completed: true, unlocked_until: new Date(Date.now() + 15 * 60_000).toISOString() };
    }
    case "session": {
      const s = sessions.get(p.token_hash);
      if (!s) return {};
      return {
        state: "authenticated",
        ciphertext: s.ciphertext,
        user_id: s.user_id,
        native_session_id: s.native_session_id,
        pin_configured: true,
        unlocked_until: new Date(Date.now() + 15 * 60_000).toISOString(),
      };
    }
    case "request":
      return { accepted: true };
    default:
      return { ok: true };
  }
}

const tls = process.env.SIM_TLS_CERT
  ? { cert: readFileSync(process.env.SIM_TLS_CERT), key: readFileSync(process.env.SIM_TLS_KEY) }
  : null;
const handler = (req, res) => {
  const chunks = [];
  req.on("data", (c) => chunks.push(c));
  req.on("end", () => {
    const url = new URL(req.url, "http://sim");
    const key = `${req.method} ${url.pathname}`;
    counters.set(key, (counters.get(key) ?? 0) + 1);
    let body = {};
    try {
      body = chunks.length ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : {};
    } catch {
      body = {};
    }
    const send = (status, payload) =>
      setTimeout(() => {
        res.writeHead(status, { "content-type": "application/json" });
        res.end(JSON.stringify(payload));
      }, LATENCY);

    if (url.pathname === "/__stats") {
      res.writeHead(200, { "content-type": "application/json" });
      return res.end(JSON.stringify(Object.fromEntries(counters)));
    }
    if (url.pathname === "/rest/v1/rpc/eva_patient_public_plan_catalog")
      return send(200, { plans: PLANS });
    if (url.pathname === "/rest/v1/rpc/eva_patient_auth_command")
      return send(200, authCommand(body.p_action, body.p_payload ?? {}));
    if (url.pathname === "/rest/v1/rpc/eva_patient_auth_session_gate") return send(200, true);
    if (url.pathname.startsWith("/rest/v1/rpc/"))
      return send(200, { ok: true, rpc: url.pathname.slice(13), plans: PLANS });
    if (url.pathname === "/auth/v1/token") {
      // Login nativo (telefone + senha derivada). Devolve o usuário do pin_login.
      const userId =
        phones.get(String(body.phone ?? "").startsWith("+") ? body.phone : `+${body.phone}`) ??
        randomUUID();
      const sessionId = randomUUID();
      return send(200, {
        access_token: jwt(userId, sessionId),
        token_type: "bearer",
        expires_in: 3600,
        expires_at: Math.floor(Date.now() / 1000) + 3600,
        refresh_token: randomUUID(),
        user: {
          id: userId,
          aud: "authenticated",
          role: "authenticated",
          user_metadata: { full_name: "Paciente Sim" },
        },
      });
    }
    if (url.pathname === "/auth/v1/user") {
      const sub = subOf(req.headers.authorization);
      return sub
        ? send(200, {
            id: sub,
            aud: "authenticated",
            role: "authenticated",
            user_metadata: { full_name: "Paciente Sim" },
          })
        : send(401, { message: "invalid" });
    }
    if (url.pathname.startsWith("/auth/v1/")) return send(200, {});
    if (url.pathname.startsWith("/functions/v1/")) return send(200, { ok: true });
    return send(404, { error: "not_found" });
  });
};
const server = tls ? createHttps(tls, handler) : createHttp(handler);

server.keepAliveTimeout = 65_000;
server.listen(PORT, () => console.log(`supabase-sim :${PORT} latency=${LATENCY}ms`));
