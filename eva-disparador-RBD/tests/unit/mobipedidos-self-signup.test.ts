import { describe, expect, it } from "vitest";
import {
  completeSelfSignup,
  consumeSignupLimits,
  createSelfSignupAuth,
  generateSignupCode,
  issueRecoveryCode,
  MOBIPEDIDOS_SIGNUP_MARKER,
  normalizeSignupPhone,
  parseSiteSignup,
  parseWhatsAppSignupMarker,
  runWhatsAppSignup,
  setRecoveryPassword,
  setSignupPassword,
  signupCodeMessage,
  signupLoginEmail,
  signupRateKeys,
  startSiteSignup,
  validSignupPassword,
  verifyRecoveryCode,
  verifySignupCode,
  whatsappSignupReply,
  type SelfSignupDependencies,
  type SelfSignupInput,
} from "../../supabase/functions/_shared/mobipedidos-self-signup.ts";

// CNPJ de teste com dígito válido (gerado para teste, não é empresa real).
const CNPJ = "11222333000181";
const SIGNUP_ID = "5a5a5a5a-0000-4000-8000-000000000001";
const TOKEN = "ab".repeat(32);
const LOGIN = "wa5511999990000@login.pedidos.yattatecnologia.com";
const RECOVERY_ID = "5a5a5a5a-0000-4000-8000-0000000000a1";

const site = {
  storeName: "Pizzaria Teste",
  cnpj: "11.222.333/0001-81",
  email: "Dono@Example.invalid",
  phone: "(11) 99999-0000",
  privacyAccepted: true,
};

describe("formulário do site", () => {
  it("pede nome, CNPJ, e-mail e WhatsApp; sem senha", () => {
    expect(parseSiteSignup(site)).toMatchObject({
      channel: "SITE",
      storeName: "Pizzaria Teste",
      cnpj: CNPJ,
      email: "dono@example.invalid",
      phone: "5511999990000",
    });
  });

  it.each([
    ["sem aviso de privacidade", { ...site, privacyAccepted: false }],
    ["CNPJ com dígito errado", { ...site, cnpj: "11222333000182" }],
    ["sem WhatsApp", { ...site, phone: "" }],
    ["WhatsApp curto", { ...site, phone: "123" }],
    ["senha no corpo (só depois do código)", { ...site, password: "senha-de-teste" }],
    ["sem nome", { ...site, storeName: " " }],
    ["e-mail inválido", { ...site, email: "dono" }],
  ])("recusa %s", (_case, body) => {
    expect(parseSiteSignup(body)).toBeNull();
  });

  it("número com DDD ganha o 55", () => {
    expect(normalizeSignupPhone("11 99999-0000")).toBe("5511999990000");
    expect(normalizeSignupPhone("+55 (11) 3333-4444")).toBe("551133334444");
    expect(normalizeSignupPhone("999")).toBeNull();
  });

  it("login pelo número: e-mail sintético que ninguém recebe", () => {
    expect(signupLoginEmail("5511999990000")).toBe(LOGIN);
    expect(signupLoginEmail("dono@example.invalid")).toBeNull();
  });

  it("senha de 8 a 72 bytes, com letra e número", () => {
    expect(validSignupPassword("pizza2026")).toBe(true);
    expect(validSignupPassword("curta1")).toBe(false);
    expect(validSignupPassword("somenteletras")).toBe(false);
    expect(validSignupPassword("12345678")).toBe(false);
    expect(validSignupPassword(`a1${"é".repeat(36)}`)).toBe(false);
    expect(validSignupPassword(undefined)).toBe(false);
  });

  it("código de 6 dígitos", () => {
    for (let i = 0; i < 50; i += 1) expect(generateSignupCode()).toMatch(/^\d{6}$/);
    expect(signupCodeMessage("123456")).toContain("123456");
  });
});

describe("marcador do WhatsApp", () => {
  it("tira o marcador do texto e lê os três dados", () => {
    const parsed = parseWhatsAppSignupMarker(
      `Perfeito!\n${MOBIPEDIDOS_SIGNUP_MARKER}|nome=Pizzaria Teste|cnpj=11.222.333/0001-81|email=dono@example.invalid\n`,
    );
    expect(parsed.requested).toBe(true);
    expect(parsed.data).toEqual({
      storeName: "Pizzaria Teste",
      cnpj: CNPJ,
      email: "dono@example.invalid",
    });
    expect(parsed.responseWithoutMarker).toBe("Perfeito!");
  });

  it("nenhuma resposta leva link nem pede senha", () => {
    for (const status of [
      "EMAIL_SENT",
      "DUPLICATE",
      "EMAIL_IN_USE",
      "FAILED",
      "RATE_LIMITED",
    ] as const) {
      const reply = whatsappSignupReply({ status });
      expect(reply).not.toMatch(
        /(me |nos )(mande|envie|informe) (a |sua )?senha|qual (é )?(a )?sua senha/i,
      );
      expect(reply).not.toMatch(/token=|\/verify|reset-password/);
    }
  });
});

describe("limites", () => {
  it("site: IP, número, CNPJ e e-mail; chat: conversa, CNPJ e e-mail", () => {
    const base = { phone: "5511999990000", cnpj: CNPJ, email: "a@b.co" };
    expect(
      signupRateKeys({ ...base, origin: { scope: "ip", value: "v4:1.2.3.4" } }).map((k) => k.scope),
    ).toEqual(["ip", "phone", "cnpj", "email"]);
    expect(
      signupRateKeys({ ...base, origin: { scope: "wa", value: base.phone } }).map((k) => k.scope),
    ).toEqual(["wa", "cnpj", "email"]);
  });

  it("chave sempre em hash e falha fechada no erro do banco", async () => {
    const keys: string[] = [];
    await consumeSignupLimits(
      {
        rpc: (_fn, args) => {
          keys.push(String(args.p_rate_key));
          return Promise.resolve({ data: true, error: null });
        },
        sha256Hex: (value) => Promise.resolve(`h(${value.length})`),
      },
      [{ scope: "phone", value: "5511999990000", limit: 3, windowSeconds: 3600 }],
    );
    expect(keys).toEqual(["mobipedidos-signup:phone:h(13)"]);
    await expect(
      consumeSignupLimits(
        {
          rpc: () => Promise.resolve({ data: null, error: { code: "x" } }),
          sha256Hex: (v) => Promise.resolve(v),
        },
        [{ scope: "ip", value: "x", limit: 1, windowSeconds: 1 }],
      ),
    ).rejects.toThrow("mobipedidos_signup_rate_limit_failed");
  });
});

const input: SelfSignupInput = {
  channel: "SITE",
  storeName: "Pizzaria Teste",
  cnpj: CNPJ,
  email: "dono@example.invalid",
  ownerName: null,
  legalName: null,
  phone: "5511999990000",
  empresaId: null,
  conversationId: null,
  consent: { type: "PRIVACY_NOTICE" },
};

type Answers = Record<string, unknown>;

function deps(
  answers: Answers,
  calls: string[],
  overrides: Partial<SelfSignupDependencies> = {},
): SelfSignupDependencies {
  return {
    rpc: (fn, args) => {
      calls.push(fn === "eva_mobipedidos_signup_fail" ? `fail:${String(args.p_code)}` : fn);
      if (fn === "eva_mobipedidos_signup_otp_issue" || fn === "eva_mobipedidos_signup_otp_verify")
        calls.push(`hash:${String(args.p_code_hash)}`);
      if (
        fn === "eva_mobipedidos_signup_otp_issue" ||
        fn === "eva_mobipedidos_signup_recovery_issue"
      )
        calls.push(`device:${String(args.p_device_id)}:${String(args.p_hourly_limit)}`);
      if (
        fn === "eva_mobipedidos_signup_otp_verify" ||
        fn === "eva_mobipedidos_signup_password_claim" ||
        fn === "eva_mobipedidos_signup_recovery_verify" ||
        fn === "eva_mobipedidos_signup_recovery_claim"
      )
        calls.push(`setup:${String(args.p_setup_hash)}`);
      return Promise.resolve({ data: answers[fn] ?? null, error: null });
    },
    sha256Hex: (value) => Promise.resolve(value),
    inviteUser: (args) => {
      calls.push(`invite:${args.email}`);
      return Promise.resolve({ userId: "u-1", emailInUse: false });
    },
    resendInvite: () => {
      calls.push("resend-invite");
      return Promise.resolve(true);
    },
    deleteUser: (id) => {
      calls.push(`delete:${id}`);
      return Promise.resolve();
    },
    createLoginUser: (args) => {
      calls.push(`create:${args.loginEmail}:${args.signupId}`);
      return Promise.resolve({ userId: "u-9", exists: false });
    },
    updateLoginPassword: (id) => {
      calls.push(`password:${id}`);
      return Promise.resolve(true);
    },
    codeDigest: (key) => {
      calls.push(`digest:${key}`);
      return Promise.resolve("f".repeat(64));
    },
    generateSetupToken: () => TOKEN,
    sendCode: (args) => {
      calls.push(`send:${args.phone}:${args.code}${args.purpose ? `:${args.purpose}` : ""}`);
      return Promise.resolve(true);
    },
    generateCode: () => "123456",
    ...overrides,
  };
}

const READY = {
  status: "READY",
  deviceId: "d-1",
  instanceName: "otp",
  apiUrl: null,
  phone: "5511999990000",
  generation: 1,
};

describe("site: código do WhatsApp antes da conta (CAPTCHA opcional)", () => {
  it("reserva e manda o código; o banco recebe só o HMAC; nenhuma conta ainda", async () => {
    const calls: string[] = [];
    const outcome = await startSiteSignup(
      deps(
        {
          eva_mobipedidos_signup_reserve: {
            status: "RESERVED",
            signupId: SIGNUP_ID,
            phoneVerified: false,
          },
          eva_mobipedidos_signup_otp_issue: READY,
        },
        calls,
      ),
      input,
    );
    expect(outcome).toEqual({ status: "CODE_SENT", signupId: SIGNUP_ID });
    expect(calls).toContain("send:5511999990000:123456");
    expect(calls).toContain(`hash:${"f".repeat(64)}`);
    expect(calls).toContain("device:null:60");
    expect(calls.some((c) => c.startsWith("invite:") || c.startsWith("create:"))).toBe(false);
  });

  it("chip separado para o código vai ao banco", async () => {
    const calls: string[] = [];
    await startSiteSignup(
      deps(
        {
          eva_mobipedidos_signup_reserve: { status: "RESERVED", signupId: SIGNUP_ID },
          eva_mobipedidos_signup_otp_issue: READY,
        },
        calls,
        { otpDeviceId: "d0000000-0000-4000-8000-000000000001", codesHourlyLimit: 30 },
      ),
      input,
    );
    expect(calls).toContain("device:d0000000-0000-4000-8000-000000000001:30");
  });

  it("sem pepper não emite código (falha fechada)", async () => {
    const calls: string[] = [];
    const outcome = await startSiteSignup(
      deps({ eva_mobipedidos_signup_reserve: { status: "RESERVED", signupId: SIGNUP_ID } }, calls, {
        codeDigest: () => Promise.resolve(null),
      }),
      input,
    );
    expect(outcome).toEqual({ status: "FAILED" });
    expect(calls).not.toContain("eva_mobipedidos_signup_otp_issue");
  });

  it("limite do número segura o código: ele não sai", async () => {
    const calls: string[] = [];
    const outcome = await startSiteSignup(
      deps(
        {
          eva_mobipedidos_signup_reserve: { status: "RESERVED", signupId: SIGNUP_ID },
          eva_mobipedidos_signup_otp_issue: READY,
        },
        calls,
        { allowSendTo: () => Promise.resolve(false) },
      ),
      input,
    );
    expect(outcome).toEqual({ status: "RATE_LIMITED" });
    expect(calls.some((c) => c.startsWith("send:"))).toBe(false);
  });

  it("sem chip de OTP não manda nada", async () => {
    const calls: string[] = [];
    const outcome = await startSiteSignup(
      deps(
        {
          eva_mobipedidos_signup_reserve: { status: "RESERVED", signupId: SIGNUP_ID },
          eva_mobipedidos_signup_otp_issue: { status: "NO_ROUTE" },
        },
        calls,
      ),
      input,
    );
    expect(outcome).toEqual({ status: "NO_ROUTE" });
    expect(calls.some((c) => c.startsWith("send:"))).toBe(false);
  });

  it("voltou antes de criar a senha: outro código, nunca convite por e-mail", async () => {
    const calls: string[] = [];
    const outcome = await startSiteSignup(
      deps(
        {
          eva_mobipedidos_signup_reserve: {
            status: "PENDING",
            signupId: SIGNUP_ID,
            phoneVerified: true,
          },
          eva_mobipedidos_signup_otp_issue: READY,
        },
        calls,
      ),
      input,
    );
    expect(outcome).toEqual({ status: "CODE_SENT", signupId: SIGNUP_ID });
    expect(calls).not.toContain("resend-invite");
  });

  it("código certo: token para a senha (só o hash vai ao banco); nenhuma conta ainda", async () => {
    const calls: string[] = [];
    const outcome = await verifySignupCode(
      deps({ eva_mobipedidos_signup_otp_verify: { status: "VERIFIED" } }, calls),
      SIGNUP_ID,
      "123456",
    );
    expect(outcome).toEqual({ status: "VERIFIED", setupToken: TOKEN });
    expect(calls).toContain(`setup:mobipedidos-signup-setup:${TOKEN}`);
    expect(calls.some((c) => c.startsWith("invite:") || c.startsWith("create:"))).toBe(false);
  });

  it("código errado, vencido ou travado não cria conta", async () => {
    for (const answer of [
      { status: "INVALID", remaining: 3 },
      { status: "EXPIRED" },
      { status: "LOCKED" },
    ]) {
      const calls: string[] = [];
      const outcome = await verifySignupCode(
        deps({ eva_mobipedidos_signup_otp_verify: answer }, calls),
        SIGNUP_ID,
        "000000",
      );
      expect(outcome.status).toBe(answer.status);
      expect(calls.some((c) => c.startsWith("invite:") || c.startsWith("create:"))).toBe(false);
    }
  });

  it("código fora do formato nem chega ao banco", async () => {
    const calls: string[] = [];
    expect(await verifySignupCode(deps({}, calls), SIGNUP_ID, "12ab56")).toEqual({
      status: "INVALID",
      remaining: 0,
    });
    expect(calls).toEqual([]);
  });
});

describe("site: senha depois do código", () => {
  const CLAIM = { status: "READY", loginEmail: LOGIN, name: "Pizzaria Teste" };

  it("token certo: conta de login do número e a loja na hora", async () => {
    const calls: string[] = [];
    const outcome = await setSignupPassword(
      deps(
        {
          eva_mobipedidos_signup_password_claim: CLAIM,
          eva_mobipedidos_signup_provision_phone: { status: "PROVISIONED", storeSlug: "pizzaria" },
        },
        calls,
      ),
      SIGNUP_ID,
      TOKEN,
      "pizza2026",
    );
    expect(outcome).toEqual({ status: "PROVISIONED", storeSlug: "pizzaria", loginEmail: LOGIN });
    expect(calls).toEqual([
      "eva_mobipedidos_signup_password_claim",
      `setup:mobipedidos-signup-setup:${TOKEN}`,
      `create:${LOGIN}:${SIGNUP_ID}`,
      "eva_mobipedidos_signup_provision_phone",
    ]);
    // O e-mail de contato nunca vira conta.
    expect(calls.some((c) => c.includes("dono@example.invalid"))).toBe(false);
  });

  it("senha fraca nem chega ao banco", async () => {
    const calls: string[] = [];
    expect(await setSignupPassword(deps({}, calls), SIGNUP_ID, TOKEN, "123")).toEqual({
      status: "WEAK_PASSWORD",
    });
    expect(calls).toEqual([]);
  });

  it("token errado, vencido ou já usado: nenhuma conta", async () => {
    const calls: string[] = [];
    expect(
      await setSignupPassword(
        deps({ eva_mobipedidos_signup_password_claim: { status: "INVALID" } }, calls),
        SIGNUP_ID,
        TOKEN,
        "pizza2026",
      ),
    ).toEqual({ status: "INVALID" });
    expect(calls.some((c) => c.startsWith("create:"))).toBe(false);
  });

  it("número com conta de verdade: recusa e libera o CNPJ", async () => {
    const calls: string[] = [];
    const outcome = await setSignupPassword(
      deps({ eva_mobipedidos_signup_password_claim: CLAIM }, calls, {
        createLoginUser: () => Promise.resolve({ userId: null, exists: true }),
      }),
      SIGNUP_ID,
      TOKEN,
      "pizza2026",
    );
    expect(outcome).toEqual({ status: "PHONE_IN_USE" });
    expect(calls.slice(-2)).toEqual(["eva_mobipedidos_signup_stale_login", "fail:phone_in_use"]);
  });

  it("loja que não nasce apaga a conta criada e libera o CNPJ", async () => {
    const calls: string[] = [];
    const outcome = await setSignupPassword(
      deps(
        {
          eva_mobipedidos_signup_password_claim: CLAIM,
          eva_mobipedidos_signup_provision_phone: null,
        },
        calls,
      ),
      SIGNUP_ID,
      TOKEN,
      "pizza2026",
    );
    expect(outcome).toEqual({ status: "FAILED" });
    expect(calls.slice(-2)).toEqual(["delete:u-9", "fail:provision_failed"]);
  });

  it("e-mail de login fora do domínio sintético nunca vira conta", async () => {
    const calls: string[] = [];
    const outcome = await setSignupPassword(
      deps(
        {
          eva_mobipedidos_signup_password_claim: { ...CLAIM, loginEmail: "dono@example.invalid" },
        },
        calls,
      ),
      SIGNUP_ID,
      TOKEN,
      "pizza2026",
    );
    expect(outcome).toEqual({ status: "FAILED" });
    expect(calls.some((c) => c.startsWith("create:"))).toBe(false);
  });
});

describe("site: esqueci a senha pelo WhatsApp", () => {
  it("número com conta: código pelo chip, com o texto da troca de senha", async () => {
    const calls: string[] = [];
    const outcome = await issueRecoveryCode(
      deps({ eva_mobipedidos_signup_recovery_issue: READY }, calls),
      RECOVERY_ID,
      "5511999990000",
    );
    expect(outcome).toEqual({ status: "CODE_SENT", recoveryId: RECOVERY_ID });
    expect(calls).toContain(`digest:recovery:${RECOVERY_ID}`);
    expect(calls).toContain("send:5511999990000:123456:RECOVERY");
  });

  it("número sem conta: a mesma resposta e nada sai", async () => {
    const calls: string[] = [];
    const outcome = await issueRecoveryCode(
      deps({ eva_mobipedidos_signup_recovery_issue: { status: "SILENT" } }, calls),
      RECOVERY_ID,
      "5511999990000",
    );
    expect(outcome).toEqual({ status: "CODE_SENT", recoveryId: RECOVERY_ID });
    expect(calls.some((c) => c.startsWith("send:"))).toBe(false);
  });

  it("entrega que falha responde igual (não revela a conta)", async () => {
    const outcome = await issueRecoveryCode(
      deps({ eva_mobipedidos_signup_recovery_issue: READY }, [], {
        sendCode: () => Promise.resolve(false),
      }),
      RECOVERY_ID,
      "5511999990000",
    );
    expect(outcome).toEqual({ status: "CODE_SENT", recoveryId: RECOVERY_ID });
  });

  it("código certo devolve o token; token troca a senha uma vez", async () => {
    const calls: string[] = [];
    const d = deps(
      {
        eva_mobipedidos_signup_recovery_verify: { status: "VERIFIED" },
        eva_mobipedidos_signup_recovery_claim: {
          status: "READY",
          userId: "5a5a5a5a-0000-4000-8000-0000000000b1",
          loginEmail: LOGIN,
        },
      },
      calls,
    );
    expect(await verifyRecoveryCode(d, RECOVERY_ID, "123456")).toEqual({
      status: "VERIFIED",
      setupToken: TOKEN,
    });
    expect(await setRecoveryPassword(d, RECOVERY_ID, TOKEN, "pizza2026")).toEqual({
      status: "DONE",
      loginEmail: LOGIN,
    });
    expect(calls).toContain("password:5a5a5a5a-0000-4000-8000-0000000000b1");
  });

  it("token inválido ou senha fraca não troca nada", async () => {
    const calls: string[] = [];
    const d = deps({ eva_mobipedidos_signup_recovery_claim: { status: "INVALID" } }, calls);
    expect(await setRecoveryPassword(d, RECOVERY_ID, TOKEN, "123")).toEqual({
      status: "WEAK_PASSWORD",
    });
    expect(await setRecoveryPassword(d, RECOVERY_ID, TOKEN, "pizza2026")).toEqual({
      status: "INVALID",
    });
    expect(calls.some((c) => c.startsWith("password:"))).toBe(false);
  });
});

describe("WhatsApp: a conversa prova o número", () => {
  it("reserva e convida, sem código", async () => {
    const calls: string[] = [];
    const outcome = await runWhatsAppSignup(
      deps(
        {
          eva_mobipedidos_signup_reserve: {
            status: "RESERVED",
            signupId: SIGNUP_ID,
            phoneVerified: true,
          },
        },
        calls,
      ),
      { ...input, channel: "WHATSAPP" },
    );
    expect(outcome).toEqual({ status: "EMAIL_SENT" });
    expect(calls).toEqual(["eva_mobipedidos_signup_reserve", "invite:dono@example.invalid"]);
  });

  it("flag desligada ou CNPJ repetido não cria conta", async () => {
    for (const status of ["DISABLED", "DUPLICATE", "RATE_LIMITED"]) {
      const calls: string[] = [];
      expect(
        await runWhatsAppSignup(deps({ eva_mobipedidos_signup_reserve: { status } }, calls), {
          ...input,
          channel: "WHATSAPP",
        }),
      ).toEqual({ status });
      expect(calls).toEqual(["eva_mobipedidos_signup_reserve"]);
    }
  });
});

describe("completeSelfSignup", () => {
  const rpc: SelfSignupDependencies["rpc"] = () =>
    Promise.resolve({ data: { status: "PROVISIONED", storeSlug: "pizzaria-teste" }, error: null });

  it("sem e-mail confirmado a loja não nasce", async () => {
    expect(
      await completeSelfSignup(
        { rpc },
        {
          id: "u-1",
          email_confirmed_at: null,
          app_metadata: { eva_mobipedidos_signup: SIGNUP_ID },
        },
      ),
    ).toEqual({ status: "NOT_CONFIRMED" });
  });

  it("confirmado e marcado: a loja nasce", async () => {
    expect(
      await completeSelfSignup(
        { rpc },
        {
          id: "u-1",
          email_confirmed_at: "2026-11-09T00:00:00Z",
          app_metadata: { eva_mobipedidos_signup: SIGNUP_ID },
        },
      ),
    ).toEqual({ status: "PROVISIONED", storeSlug: "pizzaria-teste" });
  });
});

describe("createSelfSignupAuth", () => {
  it("convite por e-mail com a marca do cadastro; nunca senha", async () => {
    const invites: Record<string, unknown>[] = [];
    const marks: Record<string, unknown>[] = [];
    const auth = createSelfSignupAuth({
      inviteUserByEmail: (_email, options) => {
        invites.push(options);
        return Promise.resolve({ data: { user: { id: "u-3" } }, error: null });
      },
      updateUserById: (_id, body) => {
        marks.push(body);
        return Promise.resolve({ error: null });
      },
      deleteUser: () => Promise.resolve({ error: null }),
    });
    expect(
      await auth.inviteUser({ email: "dono@example.invalid", name: "Dono", signupId: SIGNUP_ID }),
    ).toEqual({ userId: "u-3", emailInUse: false });
    expect(invites[0]).toMatchObject({
      redirectTo: "https://pedidos.yattatecnologia.com/reset-password",
    });
    expect(invites[0]).not.toHaveProperty("password");
    expect(invites[0].data).toEqual({ full_name: "Dono" });
    expect(marks[0]).toEqual({ app_metadata: { eva_mobipedidos_signup: SIGNUP_ID } });
  });

  it("site: conta de login confirmada, com a marca no app_metadata", async () => {
    const created: Record<string, unknown>[] = [];
    const auth = createSelfSignupAuth({
      createUser: (body) => {
        created.push(body);
        return Promise.resolve({ data: { user: { id: "u-4" } }, error: null });
      },
      inviteUserByEmail: () => Promise.resolve({ data: null, error: null }),
      updateUserById: () => Promise.resolve({ error: null }),
      deleteUser: () => Promise.resolve({ error: null }),
    });
    expect(
      await auth.createLoginUser!({
        loginEmail: LOGIN,
        password: "pizza2026",
        name: "Dono",
        signupId: SIGNUP_ID,
      }),
    ).toEqual({ userId: "u-4", exists: false });
    expect(created[0]).toEqual({
      email: LOGIN,
      password: "pizza2026",
      email_confirm: true,
      user_metadata: { full_name: "Dono" },
      app_metadata: { eva_mobipedidos_signup: SIGNUP_ID },
    });
  });
});
