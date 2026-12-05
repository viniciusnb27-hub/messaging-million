import {
  clientIp,
  createPublicOnboardingHandler,
  ipRateKey,
  GENERIC_REJECTION,
  parseOnboardingPayload,
  PRIVACY_NOTICE_VERSION_PENDING,
  type PublicOnboardingDependencies,
  type SubmitResult,
} from "./handler.ts";

// Valores fictícios só para teste; nenhum é credencial ou dado real.
const ENV = {
  DATA_ENCRYPTION_KEY: "teste-chave-cifragem",
  PUBLIC_PAYMENT_SECURITY_PEPPER: "teste-pepper",
};
const ORIGIN = "https://cadastro.exemplo.test";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function assert(condition: unknown, message: string) {
  if (!condition) throw new Error(message);
}

const VALID = {
  fullName: "Maria Ficticia da Silva",
  phone: "(41) 99999-0000",
  email: "maria@exemplo.test",
  offerCode: "COMBO",
  privacyAccepted: true,
  organizationId: "00000000-0000-4000-8000-000000000999",
};

function setup(
  env: Record<string, string> = ENV,
  result: SubmitResult = {
    status: "CREATED",
    onboardingId: "11111111-1111-4111-8111-111111111111",
  },
  captcha = true,
) {
  const submitted: Record<string, unknown>[] = [];
  const captchaCalls: unknown[] = [];
  const dependencies: PublicOnboardingDependencies = {
    env: { get: (name) => env[name] },
    submit: (input) => {
      submitted.push(input);
      return Promise.resolve(result);
    },
    verifyCaptcha: (input) => {
      captchaCalls.push(input);
      return Promise.resolve(captcha);
    },
    now: () => new Date("2026-10-17T12:00:00Z"),
  };
  return { handler: createPublicOnboardingHandler(dependencies), submitted, captchaCalls };
}

async function post(
  handler: (request: Request) => Promise<Response>,
  body: unknown,
  headers: Record<string, string> = { origin: ORIGIN },
) {
  const response = await handler(
    new Request("https://projeto.test/functions/v1/public-onboarding", {
      method: "POST",
      headers: { "content-type": "application/json", "x-forwarded-for": "203.0.113.7", ...headers },
      body: typeof body === "string" ? body : JSON.stringify(body),
    }),
  );
  return { status: response.status, body: (await response.json()) as Record<string, any> };
}

Deno.test("empresa sai do domínio, não do corpo", async () => {
  const { handler, submitted } = setup();
  const result = await post(handler, VALID);
  assertEquals(result.status, 201);
  assertEquals(submitted.length, 1);
  const input = submitted[0];
  assertEquals(input.hostname, "cadastro.exemplo.test");
  assertEquals(input.organizationId, undefined, "organizationId do corpo é ignorado");
  assertEquals(input.interestedProducts, ["FUNERAL", "TELEMEDICINE"]);
  assertEquals(input.contactMasked, "***0000");
});

Deno.test("sem Origin não grava", async () => {
  const { handler, submitted } = setup();
  const result = await post(handler, VALID, {});
  assertEquals(result.status, 400);
  assertEquals(result.body.error.message, GENERIC_REJECTION);
  assertEquals(submitted.length, 0);
});

Deno.test("só hashes de IP e telefone vão para o limite", async () => {
  const { handler, submitted } = setup();
  await post(handler, VALID);
  const input = submitted[0];
  const text = JSON.stringify({ ...input, encryptedContact: "" });
  assert(/^[0-9a-f]{64}$/.test(String(input.ipHash)), "ipHash");
  assert(/^[0-9a-f]{64}$/.test(String(input.phoneHash)), "phoneHash");
  assert(!text.includes("203.0.113.7"), "IP em claro");
  assert(!text.includes("41999990000"), "telefone em claro");
  assert(!text.includes("maria@exemplo.test"), "e-mail em claro");
  assertEquals(input.ipLimit, 20);
  assertEquals(input.phoneLimit, 3);
  assertEquals(input.orgLimit, 200, "teto por empresa (sugestão)");
  assert(/^[0-9a-f]{64}$/.test(String(input.contactHash)), "contactHash");
  assert(input.contactHash !== input.phoneHash, "contactHash separado do hash do limite");
});

Deno.test("contactHash usa o pepper (não é SHA-256 puro do telefone)", async () => {
  const first = setup();
  const second = setup({ ...ENV, PUBLIC_PAYMENT_SECURITY_PEPPER: "outro-pepper" });
  await post(first.handler, VALID);
  await post(second.handler, VALID);
  assert(first.submitted[0].contactHash !== second.submitted[0].contactHash, "pepper não usado");
});

function requestWith(headers: Record<string, string>) {
  return new Request("https://projeto.test/", { headers });
}

Deno.test("IP do limite não é o que o cliente escreve no começo do x-forwarded-for", async () => {
  // O cliente manda um valor falso; o proxy acrescenta o IP real no fim.
  assertEquals(
    clientIp(requestWith({ "x-forwarded-for": "1.1.1.1, 198.51.100.20" }))?.key,
    "v4:198.51.100.20",
  );
  // cf-connecting-ip (sobrescrito pelo Cloudflare) vence o x-forwarded-for.
  assertEquals(
    clientIp(requestWith({ "cf-connecting-ip": "203.0.113.9", "x-forwarded-for": "1.1.1.1" }))?.key,
    "v4:203.0.113.9",
  );
  // Proxies nossos depois do IP real.
  assertEquals(
    clientIp(requestWith({ "x-forwarded-for": "9.9.9.9, 198.51.100.20, 10.0.0.1" }), 1)?.key,
    "v4:198.51.100.20",
  );
  // x-real-ip sozinho não vale (o cliente pode escrever).
  assertEquals(clientIp(requestWith({ "x-real-ip": "198.51.100.20" })), null);
  assertEquals(clientIp(requestWith({ "x-forwarded-for": "lixo" })), null);

  // Trocar só o começo do x-forwarded-for não cria balde novo.
  const { handler, submitted } = setup();
  await post(handler, VALID, { origin: ORIGIN, "x-forwarded-for": "1.1.1.1, 198.51.100.20" });
  await post(handler, VALID, { origin: ORIGIN, "x-forwarded-for": "2.2.2.2, 198.51.100.20" });
  assertEquals(submitted.length, 2);
  assertEquals(submitted[0].ipHash, submitted[1].ipHash, "mesmo balde de IP");
});

Deno.test("IPv6 conta pelo prefixo /64", () => {
  assertEquals(ipRateKey("2001:db8:1:2::1"), "v6:2001:0db8:0001:0002::/64");
  assertEquals(ipRateKey("2001:DB8:1:2:aaaa:bbbb:cccc:dddd"), "v6:2001:0db8:0001:0002::/64");
  assertEquals(ipRateKey("::ffff:198.51.100.20"), "v4:198.51.100.20");
  assertEquals(ipRateKey("1:2:3"), null);
  assertEquals(ipRateKey("1::2::3"), null);
  assertEquals(ipRateKey("300.1.1.1"), null);
});

Deno.test("sem IP confiável não grava (nada de balde compartilhado)", async () => {
  const { handler, submitted } = setup();
  const result = await post(handler, VALID, { origin: ORIGIN, "x-forwarded-for": "" });
  assertEquals(result.status, 400);
  assertEquals(result.body.error.message, GENERIC_REJECTION);
  assertEquals(submitted.length, 0);
});

Deno.test("consentimento gravado com versão pendente marcada", async () => {
  const { handler, submitted } = setup();
  await post(handler, { ...VALID, marketingAccepted: true });
  const consent = submitted[0].consent as Record<string, any>;
  assertEquals(consent.type, "PRIVACY_NOTICE");
  assertEquals(consent.status, "GRANTED");
  assertEquals(consent.version, PRIVACY_NOTICE_VERSION_PENDING);
  assertEquals(consent.grantedAt, "2026-10-17T12:00:00.000Z");
  assertEquals(consent.commercialCommunication, "GRANTED");
  assertEquals(consent.evidence.hostname, "cadastro.exemplo.test");
});

Deno.test("sem aceite do aviso de privacidade não grava", async () => {
  const { handler, submitted } = setup();
  const result = await post(handler, { ...VALID, privacyAccepted: false });
  assertEquals(result.status, 422);
  assertEquals(submitted.length, 0);
});

Deno.test("respostas de recusa são genéricas", async () => {
  const unavailable = setup(ENV, { status: "UNAVAILABLE" });
  const first = await post(unavailable.handler, VALID);
  assertEquals(first.status, 400);
  assertEquals(first.body.error.message, GENERIC_REJECTION);

  const limited = setup(ENV, { status: "RATE_LIMITED" });
  assertEquals((await post(limited.handler, VALID)).status, 429);

  const broken = createPublicOnboardingHandler({
    env: { get: (name) => (ENV as Record<string, string>)[name] },
    submit: () => Promise.reject(new Error("relation sales_intents detalhe interno")),
  });
  const failure = await post(broken, VALID);
  assertEquals(failure.status, 500);
  assert(!JSON.stringify(failure.body).includes("sales_intents"), "detalhe interno vazou");
});

Deno.test("configuração faltando recusa", async () => {
  const { handler, submitted } = setup({ DATA_ENCRYPTION_KEY: "x" });
  assertEquals((await post(handler, VALID)).status, 503);
  assertEquals(submitted.length, 0);
});

Deno.test("CAPTCHA desligado por padrão e obrigatório quando ligado", async () => {
  const off = setup();
  await post(off.handler, VALID);
  assertEquals(off.captchaCalls.length, 0, "desligado não chama o provedor");

  const onEnv = {
    ...ENV,
    PUBLIC_ONBOARDING_CAPTCHA_PROVIDER: "turnstile",
    PUBLIC_ONBOARDING_CAPTCHA_SECRET: "teste-captcha",
  };
  const noToken = setup(onEnv);
  assertEquals((await post(noToken.handler, VALID)).status, 400, "sem token");
  assertEquals(noToken.submitted.length, 0);

  const failed = setup(onEnv, undefined, false);
  assertEquals((await post(failed.handler, { ...VALID, captchaToken: "tok" })).status, 400);
  assertEquals(failed.submitted.length, 0);

  const passed = setup(onEnv);
  assertEquals((await post(passed.handler, { ...VALID, captchaToken: "tok" })).status, 201);

  const missingSecret = setup({ ...ENV, PUBLIC_ONBOARDING_CAPTCHA_PROVIDER: "turnstile" });
  assertEquals((await post(missingSecret.handler, VALID)).status, 503, "ligado sem segredo");
  const unknown = setup({ ...ENV, PUBLIC_ONBOARDING_CAPTCHA_PROVIDER: "outro" });
  assertEquals((await post(unknown.handler, VALID)).status, 503, "provedor desconhecido");
});

Deno.test("validação do corpo", () => {
  assertEquals(parseOnboardingPayload({ ...VALID, phone: "123" }), null, "telefone curto");
  assertEquals(parseOnboardingPayload({ ...VALID, offerCode: "OUTRO" }), null, "oferta");
  assertEquals(parseOnboardingPayload({ ...VALID, email: "sem-arroba" }), null, "e-mail");
  assertEquals(
    parseOnboardingPayload({ ...VALID, referralCode: "a b" }),
    null,
    "código de indicação",
  );
  assertEquals(parseOnboardingPayload({ ...VALID, fullName: "  " }), null, "nome");
  assertEquals(parseOnboardingPayload(null), null);
  assertEquals(parseOnboardingPayload({ ...VALID })?.phone, "41999990000");
});

Deno.test("corpo grande ou JSON inválido", async () => {
  const { handler, submitted } = setup();
  assertEquals((await post(handler, "{nao-json")).status, 422);
  assertEquals((await post(handler, { ...VALID, fullName: "x".repeat(20_000) })).status, 413);
  assertEquals(submitted.length, 0);
});
