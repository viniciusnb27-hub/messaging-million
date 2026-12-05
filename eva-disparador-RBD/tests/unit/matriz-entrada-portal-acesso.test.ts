/**
 * Matriz de entrada, portal do paciente: primeiro acesso, login/PIN e sessão.
 * Roda o BFF real (createPatientAuthResponse) com um Supabase sintético.
 * Nada sai da máquina: sem WhatsApp, e-mail, Auth ou banco reais.
 * IDs [PAC-NN] entram na tabela caso -> resultado do relatório.
 */
import { describe, expect, it } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken, sealNativeSession } from "@/lib/patient-auth-crypto";
import { isTrivialPatientPin } from "@/lib/patient-pin-policy";
import { patientWhatsAppPhone } from "@/lib/patient-phone-format";
import {
  PATIENT_OTP_EXPIRED_MESSAGE,
  PATIENT_OTP_TOO_MANY_MESSAGE,
  PATIENT_OTP_WRONG_MESSAGE,
  patientOtpRefusalMessage,
} from "@/lib/patient-otp-timing";

const ORIGIN = "https://app.mobimedical.com.br";
const TRUST = "__Host-eva-patient-trust";
const BROWSER = "__Host-eva-patient-browser";
const CHALLENGE = "__Host-eva-patient-challenge";
const REGISTRATION = "__Host-eva-patient-registration";
const PHONE_ENROLL = "__Host-eva-patient-phone-enroll";
const KEY = Buffer.alloc(32, 17).toString("base64");
const USER_ID = "22222222-2222-4222-8222-222222222222";
const SESSION_ID = "33333333-3333-4333-8333-333333333333";
const LEASE = "66666666-6666-4666-8666-666666666666";
const LOGIN_ID = "55555555-5555-4555-8555-555555555555";
const CPF = "52998224725";
const NOME = "Paciente de Teste";
const CELULAR = "41999998888";
const t = (c: string) => c.repeat(43);

const env = (): NodeJS.ProcessEnv =>
  ({
    EVA_PATIENT_AUTH_ENABLED: "true",
    EVA_PATIENT_AUTH_ENCRYPTION_KEY: KEY,
    EVA_PATIENT_AUTH_PEPPER: Buffer.alloc(32, 29).toString("base64url"),
    SUPABASE_URL: "https://synthetic-project.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
    SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
  }) as NodeJS.ProcessEnv;

const accessToken = () =>
  `header.${Buffer.from(JSON.stringify({ session_id: SESSION_ID })).toString("base64url")}.signature`;
const user = { id: USER_ID, user_metadata: { full_name: NOME } };
const tokenResponse = (expiresAt = 1_900_000_000) => ({
  access_token: accessToken(),
  refresh_token: "refresh-sintetico",
  expires_in: 3600,
  expires_at: expiresAt,
  token_type: "bearer",
  user,
});
const sealedFor = (trust: string, expiresAt = 1_900_000_000) =>
  sealNativeSession(
    { access_token: accessToken(), refresh_token: "refresh-sintetico", expires_at: expiresAt },
    KEY,
    hashBrowserToken(trust),
  );

type Cmd = (action: string, payload: Record<string, unknown>) => unknown;
type Hit = { path: string; method: string; body: Record<string, unknown> | null };

function bff(opts: {
  command?: Cmd;
  auth?: (url: URL, body: Record<string, unknown> | null) => Response | unknown;
  edge?: (name: string, body: Record<string, unknown>) => Response | unknown;
  admin?: (url: URL, body: Record<string, unknown> | null) => Response | unknown;
}) {
  const hits: Hit[] = [];
  const json = (v: unknown, status = 200) =>
    new Response(JSON.stringify(v), { status, headers: { "content-type": "application/json" } });
  const wrap = (v: unknown) => (v instanceof Response ? v : json(v ?? {}));
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = typeof init.body === "string" ? JSON.parse(init.body) : null;
    hits.push({ path: url.pathname, method: init.method ?? "GET", body });
    if (url.pathname.endsWith("/rpc/eva_patient_auth_command"))
      return wrap(opts.command?.(String(body?.p_action), body?.p_payload ?? {}));
    if (url.pathname.endsWith("/rpc/eva_patient_auth_session_gate")) return json(true);
    if (url.pathname.startsWith("/functions/v1/"))
      return wrap(opts.edge?.(url.pathname.split("/").pop() ?? "", body ?? {}));
    if (url.pathname.startsWith("/auth/v1/admin/")) return wrap(opts.admin?.(url, body) ?? {});
    if (url.pathname.startsWith("/auth/v1/")) return wrap(opts.auth?.(url, body));
    return json({});
  };
  const actions = () =>
    hits
      .filter((h) => h.path.endsWith("/eva_patient_auth_command"))
      .map((h) => String(h.body?.p_action));
  const payload = (action: string) =>
    hits.find((h) => h.path.endsWith("/eva_patient_auth_command") && h.body?.p_action === action)
      ?.body?.p_payload as Record<string, unknown> | undefined;
  return { fetchImpl, hits, actions, payload };
}

async function call(
  path: string,
  body: unknown,
  server: ReturnType<typeof bff>,
  cookie = "",
  method = "POST",
) {
  const headers: Record<string, string> = { cookie };
  if (method === "POST") {
    headers.origin = ORIGIN;
    headers["sec-fetch-site"] = "same-origin";
    headers["content-type"] = "application/json";
  }
  const response = await createPatientAuthResponse(
    new Request(`${ORIGIN}/api/patient-auth${path}`, {
      method,
      headers,
      ...(method === "POST" ? { body: JSON.stringify(body) } : {}),
    }),
    { env: env(), fetchImpl: server.fetchImpl },
  );
  const text = await response.text();
  return {
    status: response.status,
    body: text ? (JSON.parse(text) as Record<string, unknown>) : {},
    cookies: response.headers.getSetCookie?.() ?? [],
  };
}
const setsCookie = (cookies: string[], name: string) =>
  cookies.some(
    (c) => c.startsWith(`${name}=`) && !c.startsWith(`${name}=;`) && !/Max-Age=0/i.test(c),
  );
const clearsCookie = (cookies: string[], name: string) =>
  cookies.some((c) => c.startsWith(`${name}=`) && /Max-Age=0/i.test(c));

const aceito = (v: unknown) =>
  new Response(JSON.stringify(v), { status: 202, headers: { "content-type": "application/json" } });
const cadastro = { fullName: NOME, cpf: CPF, phone: CELULAR, consentAccepted: true };

describe("[PAC-0x] Primeiro acesso do portal", () => {
  it("[PAC-01] CPF novo: pede o código por WhatsApp e, com o código certo, abre a sessão sem PIN", async () => {
    const s = bff({
      command: (a) => {
        if (a === "registration_verify_reserve")
          return { phone: "+5541999998888", lease: LEASE, user_id: USER_ID };
        return {};
      },
      edge: (name) =>
        name.endsWith("start")
          ? aceito({ challenge: "desafio-sintetico" })
          : { completed: true, unlocked_until: "2099-01-01T00:00:00Z" },
      auth: (url) => (url.pathname.endsWith("/verify") ? tokenResponse() : {}),
    });
    const inicio = await call("/registration/start", cadastro, s);
    expect(inicio.status).toBe(202);
    expect(inicio.body.accepted).toBe(true);
    // Celular canônico (55 + DDD + 9 dígitos) vai para o Edge de cadastro.
    const startHit = s.hits.find((h) => h.path.endsWith("self-registration-start"));
    expect(startHit?.body?.phone).toBe("5541999998888");
    expect(setsCookie(inicio.cookies, REGISTRATION)).toBe(true);
    const registro = inicio.cookies.find((c) => c.startsWith(`${REGISTRATION}=`))!.split(";")[0];
    const navegador = inicio.cookies.find((c) => c.startsWith(`${BROWSER}=`))!.split(";")[0];
    const fim = await call(
      "/registration/complete",
      { ...cadastro, otp: "123456" },
      s,
      `${registro}; ${navegador}`,
    );
    expect(fim.status).toBe(200);
    expect(fim.body).toMatchObject({
      state: "authenticated",
      completed: true,
      pinConfigured: false,
    });
    expect(setsCookie(fim.cookies, TRUST)).toBe(true);
    expect(JSON.stringify(fim.body)).not.toMatch(/access_token|refresh_token/);
  });

  it("[PAC-02] CPF já cadastrado: a resposta é igual à do CPF novo e o código vai para o WhatsApp da conta", async () => {
    const s = bff({
      command: (a) => (a === "request" ? { phone: "+5541999998888" } : {}),
      edge: () => aceito({ existingAccount: true }),
    });
    const r = await call("/registration/start", cadastro, s);
    expect(r.status).toBe(202);
    expect(r.body).toEqual({ accepted: true });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(s.actions()).toContain("request");
    // Nenhuma pista de que o CPF já existe na resposta.
    expect(JSON.stringify(r.body)).not.toMatch(/exist|cadastrad|already/i);
  });

  it("[PAC-02c] CPF já cadastrado com outro celular: o código vai só para o do cadastro, mostrado pelo final", async () => {
    const s = bff({
      command: (a) =>
        a === "request" ? { phone: "+5541999006327", phone_tail: "27", typed_matches: false } : {},
      edge: () => aceito({ existingAccount: true }),
    });
    const r = await call("/registration/start", cadastro, s);
    expect(r.status).toBe(202);
    expect(r.body).toEqual({ accepted: true, existingAccount: true, phoneTail: "27" });
    expect(s.payload("request")).toMatchObject({ identifier: CPF, typed_phone: "5541999998888" });
    await new Promise((resolve) => setTimeout(resolve, 20));
    const otp = s.hits.filter((h) => h.path.endsWith("/auth/v1/otp"));
    expect(otp.length).toBe(1);
    expect(JSON.stringify(otp[0].body)).toContain("5541999006327");
    // O número digitado, que não é do cadastro, nunca recebe código.
    expect(JSON.stringify(otp.map((h) => h.body))).not.toContain("5541999998888");
  });

  it("[PAC-02d] CPF já cadastrado com o mesmo celular: código para esse número e resposta neutra", async () => {
    const s = bff({
      command: (a) =>
        a === "request" ? { phone: "+5541999998888", phone_tail: "88", typed_matches: true } : {},
      edge: () => aceito({ existingAccount: true }),
    });
    const r = await call("/registration/start", cadastro, s);
    expect(r.body).toEqual({ accepted: true });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(s.hits.some((h) => h.path.endsWith("/auth/v1/otp"))).toBe(true);
  });

  it("[PAC-02e] CPF já cadastrado sem celular no cadastro: nenhum código e resposta neutra", async () => {
    const s = bff({
      command: (a) => (a === "request" ? { state: "no_phone" } : {}),
      edge: () => aceito({ existingAccount: true }),
    });
    const r = await call("/registration/start", cadastro, s);
    expect(r.body).toEqual({ accepted: true });
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(s.hits.some((h) => h.path.endsWith("/auth/v1/otp"))).toBe(false);
  });

  it("[PAC-02b] CPF que já tem identidade na Eva ao concluir: avisa com motivo claro (409)", async () => {
    const s = bff({
      command: (a) =>
        a === "registration_verify_reserve"
          ? { phone: "+5541999998888", lease: LEASE, user_id: USER_ID }
          : {},
      edge: () => ({ completed: false, reason: "cpf_in_use" }),
      auth: (url) => (url.pathname.endsWith("/verify") ? tokenResponse() : {}),
    });
    const cookies = `${REGISTRATION}=${t("r")}; ${BROWSER}=${t("b")}`;
    const r = await call("/registration/complete", { ...cadastro, otp: "123456" }, s, cookies);
    expect(r.status).toBe(409);
    expect(r.body.error).toBe("registration_cpf_in_use");
    expect(s.actions()).toContain("registration_verify_fail");
  });

  it.each(["11111111111", "52998224724", "123", ""])(
    "[PAC-03] CPF inválido (%s) é recusado pelo nome do campo, sem tocar no banco",
    async (cpf) => {
      const s = bff({});
      const r = await call("/registration/start", { ...cadastro, cpf }, s);
      expect(r.status).toBe(400);
      expect(r.body.error).toBe("registration_cpf_invalid");
      expect(s.hits).toHaveLength(0);
      const login = await call("/pin/login", { cpf, pin: "5307" }, s);
      expect(login.status).toBe(400);
      expect(s.hits).toHaveLength(0);
    },
  );

  it("[PAC-04] Celular fixo é recusado no cadastro e na confirmação do celular", async () => {
    expect(patientWhatsAppPhone("4133334444")).toMatchObject({ ok: false, reason: "landline" });
    const s = bff({});
    const r = await call("/registration/start", { ...cadastro, phone: "4133334444" }, s);
    expect(r.status).toBe(400);
    expect(r.body.error).toBe("registration_phone_landline");
    const confirmacao = await call(
      "/phone/request",
      { phone: "4133334444" },
      s,
      `${TRUST}=${t("a")}`,
    );
    expect(confirmacao.status).toBe(400);
    expect(confirmacao.body.error).toBe("phone_landline");
    expect(s.hits).toHaveLength(0);
  });

  it("[PAC-04b] Celular digitado como 55DDD sem + não vira outro DDD", async () => {
    expect(patientWhatsAppPhone("5541999998888")).toMatchObject({
      ok: true,
      international: "5541999998888",
    });
    expect(patientWhatsAppPhone("(41) 99999-8888")).toMatchObject({
      ok: true,
      international: "5541999998888",
    });
  });

  it("[PAC-05] Celular usado por outra conta: recusa 409 no pedido e na gravação", async () => {
    const pedido = bff({
      command: (a) => (a === "phone_enroll_request" ? { state: "phone_in_use" } : {}),
    });
    const r1 = await call("/phone/request", { phone: CELULAR }, pedido, `${TRUST}=${t("a")}`);
    expect(r1.status).toBe(409);
    expect(r1.body.error).toBe("phone_in_use");

    const grava = bff({
      command: (a) =>
        a === "phone_enroll_verify"
          ? { user_id: USER_ID, lease: LEASE, phone: "+5541999998888" }
          : {},
      admin: () => new Response(JSON.stringify({ msg: "phone exists" }), { status: 422 }),
    });
    const r2 = await call(
      "/phone/verify",
      { code: "123456" },
      grava,
      `${TRUST}=${t("a")}; ${PHONE_ENROLL}=${t("e")}`,
    );
    expect(r2.status).toBe(409);
    expect(r2.body.error).toBe("phone_in_use");
  });

  it("[PAC-06] OTP errado ou vencido: 401 sem pista e libera nova tentativa; mensagens da tela por motivo", async () => {
    const errado = bff({
      command: (a) =>
        a === "verify_reserve" ? { phone: "+5541999998888", lease: LEASE, user_id: USER_ID } : {},
      auth: (url) =>
        url.pathname.endsWith("/verify")
          ? new Response(JSON.stringify({ msg: "Token has expired or is invalid" }), {
              status: 403,
            })
          : {},
    });
    const r = await call(
      "/otp/verify",
      { code: "000000", cpf: CPF },
      errado,
      `${BROWSER}=${t("b")}; ${CHALLENGE}=${t("c")}`,
    );
    expect(r.status).toBe(401);
    expect(r.body.error).toBe("authentication_required");
    expect(errado.actions()).toContain("verify_fail");
    expect(setsCookie(r.cookies, TRUST)).toBe(false);

    // Sem desafio reservado (código nunca pedido ou já usado): também 401.
    const semDesafio = bff({ command: () => ({}) });
    const r2 = await call(
      "/otp/verify",
      { code: "123456", cpf: CPF },
      semDesafio,
      `${BROWSER}=${t("b")}; ${CHALLENGE}=${t("c")}`,
    );
    expect(r2.status).toBe(401);

    const agora = Date.now();
    expect(patientOtpRefusalMessage(agora - 11 * 60_000, 0)).toBe(PATIENT_OTP_EXPIRED_MESSAGE);
    expect(patientOtpRefusalMessage(agora - 60_000, 5)).toBe(PATIENT_OTP_TOO_MANY_MESSAGE);
    expect(patientOtpRefusalMessage(agora - 60_000, 1)).toBe(PATIENT_OTP_WRONG_MESSAGE);
  });

  it("[PAC-06b] Código com formato errado nunca chega ao banco", async () => {
    const s = bff({});
    for (const code of ["12345", "1234567", "abcdef", ""]) {
      const r = await call(
        "/otp/verify",
        { code, cpf: CPF },
        s,
        `${BROWSER}=${t("b")}; ${CHALLENGE}=${t("c")}`,
      );
      expect(r.status).toBe(400);
    }
    expect(s.hits).toHaveLength(0);
  });

  it("[PAC-07] Reenvio: mantém os desafios anteriores; sem cadastro em andamento não reenvia", async () => {
    const s = bff({ command: (a) => (a === "request" ? { phone: "+5541999998888" } : {}) });
    const primeiro = await call("/otp/request", { identifier: CPF }, s);
    expect(primeiro.status).toBe(202);
    const c1 = primeiro.cookies.find((c) => c.startsWith(`${CHALLENGE}=`))!.split(";")[0];
    const b1 = primeiro.cookies.find((c) => c.startsWith(`${BROWSER}=`))!.split(";")[0];
    const segundo = await call("/otp/request", { identifier: CPF }, s, `${b1}; ${c1}`);
    const c2 = segundo.cookies.find((c) => c.startsWith(`${CHALLENGE}=`))!.split(";")[0];
    expect(c2.split("=")[1].split(".").length).toBe(2);
    expect(c2.split("=")[1].split(".")).toContain(c1.split("=")[1].split(".")[0]);

    const semCadastro = bff({});
    const r = await call("/registration/start", { ...cadastro, resend: true }, semCadastro);
    expect(r.status).toBe(401);
  });

  it("[PAC-08] Limite de pedidos: a tela recebe sempre a mesma resposta neutra; o celular tem 429 próprio", async () => {
    const limitado = bff({ command: () => ({ state: "rate_limited" }) });
    const r = await call("/otp/request", { identifier: CPF }, limitado);
    expect(r.status).toBe(202);
    expect(r.body.message).toMatch(/^Se houver uma conta/);
    const livre = bff({ command: () => ({ phone: "+5541999998888" }) });
    const r2 = await call("/otp/request", { identifier: CPF }, livre);
    expect(r2.body).toEqual(r.body);

    const celular = bff({
      command: (a) => (a === "phone_enroll_request" ? { state: "rate_limited" } : {}),
    });
    const r3 = await call("/phone/request", { phone: CELULAR }, celular, `${TRUST}=${t("a")}`);
    expect(r3.status).toBe(429);
    expect(r3.body.error).toBe("phone_rate_limited");
  });
});

describe("[PAC-1x] Login com PIN, esqueci o PIN e contas com e sem celular", () => {
  const loginOk = () =>
    bff({
      command: (a) => {
        if (a === "pin_login")
          return {
            mode: "session",
            user_id: USER_ID,
            login_id: LOGIN_ID,
            lease: LEASE,
            phone: "+5541999998888",
            credential_version: 1,
          };
        if (a === "pin_login_complete")
          return { completed: true, unlocked_until: "2099-01-01T00:00:00Z" };
        return {};
      },
      auth: (url) => (url.pathname.includes("/token") ? tokenResponse() : {}),
    });

  it("[PAC-10] PIN certo abre a sessão e guarda a confiança no navegador", async () => {
    const s = loginOk();
    const r = await call("/pin/login", { cpf: CPF, pin: "5307" }, s);
    expect(r.status).toBe(200);
    expect(r.body).toMatchObject({ state: "authenticated", pinConfigured: true });
    expect(setsCookie(r.cookies, TRUST)).toBe(true);
    // O PIN em si nunca é enviado ao banco, só o segredo derivado.
    expect(JSON.stringify(s.hits.map((h) => h.body))).not.toContain('"5307"');
  });

  it("[PAC-11] PIN errado, CPF desconhecido e conta inelegível têm a mesma resposta 401", async () => {
    const respostas = [];
    for (const reserved of [{ state: "invalid" }, {}, { mode: "none" }]) {
      const s = bff({ command: (a) => (a === "pin_login" ? reserved : {}) });
      const r = await call("/pin/login", { cpf: CPF, pin: "5307" }, s);
      respostas.push([r.status, r.body]);
    }
    expect(
      respostas.every(([st, b]) => st === 401 && (b as { error?: string }).error === "pin_invalid"),
    ).toBe(true);
  });

  it("[PAC-12] Bloqueio após erros: 429 pin_locked / pin_rate_limited, e nenhuma sessão é aberta", async () => {
    for (const [state, erro] of [
      ["locked", "pin_locked"],
      ["rate_limited", "pin_rate_limited"],
    ] as const) {
      const s = bff({ command: (a) => (a === "pin_login" ? { state } : {}) });
      const r = await call("/pin/login", { cpf: CPF, pin: "5307" }, s);
      expect(r.status).toBe(429);
      expect(r.body.error).toBe(erro);
      expect(setsCookie(r.cookies, TRUST)).toBe(false);
      expect(s.hits.some((h) => h.path.includes("/auth/v1/token"))).toBe(false);
    }
  });

  it("[PAC-13] Desbloqueio: o código do WhatsApp suspende a pausa do PIN e o PIN volta a entrar", async () => {
    const verify = bff({
      command: (a) => {
        if (a === "verify_reserve")
          return { phone: "+5541999998888", lease: LEASE, user_id: USER_ID };
        if (a === "verify_complete") return { completed: true, pin_configured: true };
        return {};
      },
      auth: (url) => (url.pathname.endsWith("/verify") ? tokenResponse() : {}),
    });
    const r = await call(
      "/otp/verify",
      { code: "123456", cpf: CPF },
      verify,
      `${BROWSER}=${t("b")}; ${CHALLENGE}=${t("c")}`,
    );
    expect(r.status).toBe(200);
    expect(verify.payload("verify_complete")).toHaveProperty("pin_identifier_hash");
    // Aparelho já confiável e travado volta com o PIN sem nova sessão no Auth.
    const desbloqueio = bff({
      command: (a) =>
        a === "pin_login"
          ? { mode: "unlocked", completed: true }
          : a === "session"
            ? {
                state: "authenticated",
                user_id: USER_ID,
                native_session_id: SESSION_ID,
                pin_configured: true,
                ciphertext: sealedFor(t("a")),
              }
            : {},
      auth: (url) => (url.pathname.endsWith("/user") ? user : {}),
    });
    const r2 = await call(
      "/pin/login",
      { cpf: CPF, pin: "5307" },
      desbloqueio,
      `${TRUST}=${t("a")}`,
    );
    expect(r2.status).toBe(200);
    expect(r2.body.state).toBe("authenticated");
  });

  it("[PAC-14] Esqueci o PIN: código por WhatsApp, depois PIN novo (sem PIN fácil e só com sessão confiável)", async () => {
    expect(isTrivialPatientPin("1234")).toBe(true);
    expect(isTrivialPatientPin("5307")).toBe(false);
    const s = bff({});
    const facil = await call(
      "/pin",
      { pin: "1234", confirmation: "1234" },
      s,
      `${TRUST}=${t("a")}`,
    );
    expect(facil.status).toBe(400);
    expect(facil.body.error).toBe("pin_too_simple");
    const diferente = await call(
      "/pin",
      { pin: "5307", confirmation: "5308" },
      s,
      `${TRUST}=${t("a")}`,
    );
    expect(diferente.status).toBe(400);
    const semSessao = await call("/pin", { pin: "5307", confirmation: "5307" }, s);
    expect(semSessao.status).toBe(401);
    expect(s.hits).toHaveLength(0);
  });

  it("[PAC-15] Conta com celular: o código vai por WhatsApp (Auth) e a resposta cita o e-mail cadastrado", async () => {
    const s = bff({ command: (a) => (a === "request" ? { phone: "+5541999998888" } : {}) });
    const r = await call("/otp/request", { identifier: CPF }, s);
    expect(r.status).toBe(202);
    expect(r.body.message).toContain("WhatsApp");
    expect(r.body.message).toContain("e-mail");
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(s.hits.some((h) => h.path.endsWith("/auth/v1/otp"))).toBe(true);
    expect(s.hits.some((h) => h.path.includes("send-code"))).toBe(false);
  });

  it("[PAC-16] Conta antiga sem celular: o código vai por e-mail e a entrada exige cadastrar o celular", async () => {
    const pedido = bff({ command: (a) => (a === "request" ? { channel: "email" } : {}) });
    const r = await call("/otp/request", { identifier: CPF }, pedido);
    expect(r.status).toBe(202);
    await new Promise((resolve) => setTimeout(resolve, 20));
    const envio = pedido.hits.find((h) => h.path.endsWith("eva-patient-auth-send-code"));
    expect(envio?.body?.kind).toBe("email");
    expect(pedido.hits.some((h) => h.path.endsWith("/auth/v1/otp"))).toBe(false);

    const entrada = bff({
      command: (a) => {
        if (a === "verify_reserve")
          return {
            channel: "email",
            email: "conta-antiga@eva-homolog.test",
            lease: LEASE,
            user_id: USER_ID,
          };
        if (a === "verify_complete") return { completed: true, phone_required: true };
        return {};
      },
      admin: () => ({ hashed_token: "h".repeat(32) }),
      auth: (url) => (url.pathname.endsWith("/verify") ? tokenResponse() : {}),
    });
    // generate_link é uma rota de admin do Auth
    const e = await call(
      "/otp/verify",
      { code: "123456", cpf: CPF },
      entrada,
      `${BROWSER}=${t("b")}; ${CHALLENGE}=${t("c")}`,
    );
    expect(e.status).toBe(200);
    expect(e.body.state).toBe("phone_required");
    expect(e.body).not.toHaveProperty("user");

    // Em phone_required a sessão só libera a etapa do celular.
    const sessao = bff({ command: (a) => (a === "session" ? { state: "phone_required" } : {}) });
    const r2 = await call("/session", null, sessao, `${TRUST}=${t("a")}`, "GET");
    expect(r2.body).toMatchObject({ state: "phone_required", pinConfigured: false });
  });
});

describe("[PAC-2x] Sessão: expirada, logout e dois aparelhos", () => {
  const sessaoViva = (trust: string, ciphertext = sealedFor(trust)) =>
    bff({
      command: (a, p) =>
        a === "session" && p.token_hash === hashBrowserToken(trust)
          ? {
              state: "authenticated",
              user_id: USER_ID,
              native_session_id: SESSION_ID,
              pin_configured: true,
              ciphertext,
              unlocked_until: "2099-01-01T00:00:00Z",
            }
          : {},
      auth: (url) => (url.pathname.endsWith("/user") ? user : {}),
    });

  it("[PAC-20] Sessão expirada no banco: volta a anônimo e limpa o cookie; sem cookie também é anônimo", async () => {
    const s = bff({ command: () => ({}) });
    const r = await call("/session", null, s, `${TRUST}=${t("a")}`, "GET");
    expect(r.body).toEqual({ enabled: true, state: "anonymous" });
    expect(clearsCookie(r.cookies, TRUST)).toBe(true);
    const semCookie = await call("/session", null, bff({}), "", "GET");
    expect(semCookie.body.state).toBe("anonymous");
  });

  it("[PAC-20b] Token de acesso vencido sem refresh possível: 401; Auth fora do ar: 503 'instável', não desloga", async () => {
    const vencido = bff({
      command: (a) =>
        a === "session"
          ? {
              state: "authenticated",
              user_id: USER_ID,
              native_session_id: SESSION_ID,
              ciphertext: sealedFor(t("a"), 1),
            }
          : a === "refresh_reserve"
            ? { lease: LEASE, version: 1, ciphertext: sealedFor(t("a"), 1) }
            : {},
      auth: () => new Response(JSON.stringify({ msg: "Invalid Refresh Token" }), { status: 400 }),
    });
    const r = await call("/session", null, vencido, `${TRUST}=${t("a")}`, "GET");
    expect(r.status).toBe(401);
    const instavel = bff({
      command: (a) =>
        a === "session"
          ? {
              state: "authenticated",
              user_id: USER_ID,
              native_session_id: SESSION_ID,
              ciphertext: sealedFor(t("a")),
            }
          : {},
      auth: () => new Response("{}", { status: 503 }),
    });
    const r2 = await call("/session", null, instavel, `${TRUST}=${t("a")}`, "GET");
    expect(r2.status).toBe(503);
    expect(r2.body.error).toBe("patient_auth_unavailable");
    expect(clearsCookie(r2.cookies, TRUST)).toBe(false);
  });

  it("[PAC-21] Logout: encerra no banco, no Auth e limpa os cookies", async () => {
    const s = bff({ command: (a) => (a === "logout" ? { ciphertext: sealedFor(t("a")) } : {}) });
    const r = await call("/logout", {}, s, `${TRUST}=${t("a")}`);
    expect(r.status).toBe(200);
    expect(clearsCookie(r.cookies, TRUST)).toBe(true);
    expect(s.hits.some((h) => h.path.endsWith("/auth/v1/logout"))).toBe(true);
    const bloqueio = bff({ command: () => ({}) });
    const r2 = await call("/lock", {}, bloqueio, `${TRUST}=${t("a")}`);
    expect(r2.status).toBe(200);
    expect(bloqueio.actions()).toEqual(["lock"]);
  });

  it("[PAC-22] Dois aparelhos: cada um tem a sua confiança; sair em um não derruba o outro", async () => {
    const a = t("a"),
      b = t("d");
    const banco = new Map<string, boolean>([
      [hashBrowserToken(a), true],
      [hashBrowserToken(b), true],
    ]);
    const s = bff({
      command: (act, p) => {
        const h = String(p.token_hash);
        if (act === "logout") {
          banco.set(h, false);
          return { ciphertext: sealedFor(a) };
        }
        if (act === "session" && banco.get(h))
          return {
            state: "authenticated",
            user_id: USER_ID,
            native_session_id: SESSION_ID,
            pin_configured: true,
            ciphertext: sealedFor(h === hashBrowserToken(a) ? a : b),
            unlocked_until: "2099-01-01T00:00:00Z",
          };
        return {};
      },
      auth: (url) => (url.pathname.endsWith("/user") ? user : {}),
    });
    expect((await call("/session", null, s, `${TRUST}=${a}`, "GET")).body.state).toBe(
      "authenticated",
    );
    expect((await call("/session", null, s, `${TRUST}=${b}`, "GET")).body.state).toBe(
      "authenticated",
    );
    await call("/logout", {}, s, `${TRUST}=${a}`);
    expect((await call("/session", null, s, `${TRUST}=${a}`, "GET")).body.state).toBe("anonymous");
    expect((await call("/session", null, s, `${TRUST}=${b}`, "GET")).body.state).toBe(
      "authenticated",
    );
  });

  it("[PAC-23] Sessão válida mas portão do banco fechado (conta suspensa/trocada) é recusada", async () => {
    const s = sessaoViva(t("a"));
    const base = s.fetchImpl;
    const fechado: typeof fetch = async (input, init) =>
      String(input).endsWith("/rpc/eva_patient_auth_session_gate")
        ? new Response("false", { status: 200, headers: { "content-type": "application/json" } })
        : base(input, init);
    const r = await createPatientAuthResponse(
      new Request(`${ORIGIN}/api/patient-auth/session`, {
        headers: { cookie: `${TRUST}=${t("a")}` },
      }),
      { env: env(), fetchImpl: fechado },
    );
    expect(r.status).toBe(401);
  });

  it("[PAC-24] Origem errada ou método errado nunca chegam ao banco", async () => {
    const s = bff({});
    const r = await createPatientAuthResponse(
      new Request(`${ORIGIN}/api/patient-auth/pin/login`, {
        method: "POST",
        headers: {
          origin: "https://crm.yattatecnologia.com",
          "content-type": "application/json",
          "sec-fetch-site": "cross-site",
        },
        body: JSON.stringify({ cpf: CPF, pin: "5307" }),
      }),
      { env: env(), fetchImpl: s.fetchImpl },
    );
    expect(r.status).toBe(403);
    expect(s.hits).toHaveLength(0);
  });
});
