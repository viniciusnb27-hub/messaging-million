import {
  buildAccessCodeMessage,
  buildTextMessage,
  classifyEvaResponse,
  EVA_MESSAGES_PATH,
  EvaMessageError,
  resolveEvaMessagesConfig,
  sendEvaMessage,
  signEvaRequest,
} from "./eva-messages.ts";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, veio ${left}`);
}

function assertThrows(fn: () => unknown, contains: string) {
  try {
    fn();
  } catch (error) {
    if (!(error instanceof EvaMessageError)) throw new Error("erro de outro tipo");
    if (!error.message.includes(contains)) throw new Error(`mensagem: ${error.message}`);
    return;
  }
  throw new Error("não lançou");
}

// Dados fictícios.
const SECRET = "s".repeat(40);
const ORG = "00000000-0000-4000-8000-000000000000";
const MSG = "00000000-0000-4000-8000-000000000001";
const ENDPOINT = `https://eva.example.test${EVA_MESSAGES_PATH}`;

function env(values: Record<string, string>) {
  return (name: string) => values[name];
}

async function hmacHex(secret: string, value: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value));
  return Array.from(new Uint8Array(signature), (b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.test("L20: sem modo explícito vale EVA_MODE, e o padrão é fake", () => {
  assertEquals(resolveEvaMessagesConfig(env({})).mode, "fake");
  assertEquals(resolveEvaMessagesConfig(env({ EVA_MODE: "fake" })).mode, "fake");
  assertEquals(resolveEvaMessagesConfig(env({ EVA_MESSAGES_MODE: "off" })).mode, "off");
  // EVA_MODE=live sem segredo: nada sai.
  assertEquals(resolveEvaMessagesConfig(env({ EVA_MODE: "live" })).mode, "unconfigured");
});

Deno.test("L20: live exige endereço certo, segredo de 32 bytes e chave anon", () => {
  const ok = {
    EVA_MESSAGES_MODE: "live",
    EVA_MESSAGES_ENDPOINT: ENDPOINT,
    YATTA_SG_MESSAGES_HMAC_SECRET: SECRET,
    EVA_SUPABASE_ANON_KEY: "anon-ficticia",
  };
  assertEquals(resolveEvaMessagesConfig(env(ok)).mode, "live");
  assertEquals(
    resolveEvaMessagesConfig(env({ ...ok, YATTA_SG_MESSAGES_HMAC_SECRET: "curto" })).mode,
    "unconfigured",
  );
  assertEquals(
    resolveEvaMessagesConfig(env({ ...ok, EVA_SUPABASE_ANON_KEY: "" })).mode,
    "unconfigured",
  );
  assertEquals(
    resolveEvaMessagesConfig(
      env({
        ...ok,
        EVA_MESSAGES_ENDPOINT: "http://eva.example.test/functions/v1/super-gestor-messages",
      }),
    ).mode,
    "unconfigured",
  );
  assertEquals(
    resolveEvaMessagesConfig(
      env({ ...ok, EVA_MESSAGES_ENDPOINT: "https://eva.example.test/functions/v1/outra" }),
    ).mode,
    "unconfigured",
  );
  assertEquals(
    resolveEvaMessagesConfig(env({ ...ok, EVA_MESSAGES_MODE: "talvez" })).mode,
    "unconfigured",
  );
});

Deno.test("L20: assinatura segue o contrato (POST, caminho, timestamp, nonce, corpo)", async () => {
  const rawBody = '{"a":1}';
  const nowMs = 1_790_000_000_000;
  const headers = await signEvaRequest({
    secret: SECRET,
    anonKey: "anon-ficticia",
    rawBody,
    nowMs,
    nonce: "11111111-1111-4111-8111-111111111111",
  });
  assertEquals(headers["x-yatta-timestamp"], "1790000000");
  assertEquals(headers["x-yatta-nonce"], "11111111-1111-4111-8111-111111111111");
  assertEquals(headers.apikey, "anon-ficticia");
  assertEquals(headers.authorization, "Bearer anon-ficticia");
  const expected = await hmacHex(
    SECRET,
    `POST\n${EVA_MESSAGES_PATH}\n1790000000\n11111111-1111-4111-8111-111111111111\n${rawBody}`,
  );
  assertEquals(headers["x-yatta-signature"], expected);
  assertEquals("x-eva-signature" in headers, false);
});

Deno.test("L20: nonce novo a cada chamada", async () => {
  const one = await signEvaRequest({ secret: SECRET, anonKey: "k", rawBody: "{}" });
  const two = await signEvaRequest({ secret: SECRET, anonKey: "k", rawBody: "{}" });
  if (one["x-yatta-nonce"] === two["x-yatta-nonce"]) throw new Error("nonce repetido");
});

Deno.test("L20: WhatsApp leva só os campos do contrato", () => {
  const payload = buildTextMessage({
    tenantSlug: "luto-cruzeiro",
    organizationId: ORG,
    messageId: MSG,
    idempotencyKey: "notification:0001",
    channel: "WHATSAPP",
    category: "COLLECTION",
    to: "(11) 90000-0000",
    text: "Olá! Sua mensalidade foi registrada.",
    subject: "ignorado no WhatsApp",
    html: "<p>ignorado</p>",
  });
  assertEquals(payload, {
    tenant_slug: "luto-cruzeiro",
    organization_id: ORG,
    idempotency_key: "notification:0001",
    channel: "WHATSAPP",
    to: "(11) 90000-0000",
    message_id: MSG,
    category: "COLLECTION",
    text: "Olá! Sua mensalidade foi registrada.",
  });
});

Deno.test("L20: e-mail exige assunto e pode levar html", () => {
  const payload = buildTextMessage({
    tenantSlug: "luto-cruzeiro",
    organizationId: ORG,
    idempotencyKey: "notification:0002",
    channel: "EMAIL",
    category: "TRANSACTIONAL",
    to: "familia@example.test",
    text: "Texto",
    subject: "Assunto",
    html: "<p>Texto</p>",
  });
  assertEquals(payload.subject, "Assunto");
  assertEquals(payload.html, "<p>Texto</p>");
  assertThrows(
    () =>
      buildTextMessage({
        tenantSlug: "luto-cruzeiro",
        organizationId: ORG,
        idempotencyKey: "notification:0003",
        channel: "EMAIL",
        category: "TRANSACTIONAL",
        to: "familia@example.test",
        text: "Texto",
      }),
    "assunto",
  );
  assertThrows(
    () =>
      buildTextMessage({
        tenantSlug: "luto-cruzeiro",
        organizationId: ORG,
        idempotencyKey: "notification:0004",
        channel: "SMS",
        category: "TRANSACTIONAL",
        to: "11900000000",
        text: "Texto",
      }),
    "SMS",
  );
});

Deno.test("L20: código de acesso vai sem texto, assunto nem html", () => {
  const nowMs = Date.parse("2026-10-20T12:00:00Z");
  const payload = buildAccessCodeMessage({
    tenantSlug: "luto-cruzeiro",
    organizationId: ORG,
    messageId: MSG,
    idempotencyKey: `access-code:${MSG}`,
    channel: "EMAIL",
    to: "familia@example.test",
    code: "123456",
    expiresAt: "2026-10-20T12:09:30Z",
    nowMs,
  });
  assertEquals(payload.category, "ACCESS_CODE");
  assertEquals(payload.access_code, { code: "123456", expires_in_minutes: 10 });
  assertEquals("text" in payload || "subject" in payload || "html" in payload, false);
  assertThrows(
    () =>
      buildAccessCodeMessage({
        tenantSlug: "luto-cruzeiro",
        organizationId: ORG,
        idempotencyKey: `access-code:${MSG}`,
        channel: "WHATSAPP",
        to: "11900000000",
        code: "123456",
        expiresAt: "2026-10-20T11:59:00Z",
        nowMs,
      }),
    "expirou",
  );
});

Deno.test("L20: 4xx é definitivo; 5xx e retryable=true tentam de novo", () => {
  assertEquals(
    classifyEvaResponse(200, { ok: true, status: "SENT", messageId: "m1", retryable: false }).kind,
    "SENT",
  );
  assertEquals(
    classifyEvaResponse(403, { ok: false, code: "partner_not_linked", retryable: false }).kind,
    "REJECTED",
  );
  assertEquals(
    classifyEvaResponse(400, { ok: false, code: "invalid_payload", retryable: false }).kind,
    "REJECTED",
  );
  assertEquals(classifyEvaResponse(401, null).kind, "REJECTED");
  assertEquals(
    classifyEvaResponse(422, { ok: false, status: "SUPPRESSED", code: "recipient_opted_out" }).kind,
    "SUPPRESSED",
  );
  assertEquals(
    classifyEvaResponse(422, { ok: false, status: "REJECTED", retryable: false }).kind,
    "REJECTED",
  );
  assertEquals(
    classifyEvaResponse(503, { ok: false, code: "outbound_disabled", retryable: true }).kind,
    "RETRY",
  );
  assertEquals(classifyEvaResponse(500, null).kind, "RETRY");
  assertEquals(classifyEvaResponse(504, null).kind, "RETRY");
  assertEquals(classifyEvaResponse(429, null).kind, "RETRY");
  // Contrato: esperar e repetir.
  assertEquals(
    classifyEvaResponse(409, { ok: false, code: "delivery_in_progress", retryable: true }).kind,
    "RETRY",
  );
  // Pode ter saído: nunca repetir.
  assertEquals(
    classifyEvaResponse(502, {
      ok: false,
      status: "DELIVERY_UNKNOWN",
      code: "delivery_unknown",
      retryable: false,
    }).kind,
    "UNKNOWN",
  );
  // 200 fora do contrato não vira "enviado".
  assertEquals(classifyEvaResponse(200, { ok: false }).kind, "UNKNOWN");
});

Deno.test("L20: envio assinado, corpo bruto igual ao assinado, rede falha vira RETRY", async () => {
  const config = { endpoint: ENDPOINT, secret: SECRET, anonKey: "anon-ficticia" };
  const payload = { tenant_slug: "luto-cruzeiro", text: "ação" };
  let seen: { url: string; init: RequestInit } | null = null;
  const fetchOk = (async (url: string, init: RequestInit) => {
    seen = { url, init };
    return new Response(
      JSON.stringify({ ok: true, status: "SENT", messageId: "m1", retryable: false }),
      {
        status: 200,
      },
    );
  }) as unknown as typeof fetch;
  const sent = await sendEvaMessage(config, payload, { fetchImpl: fetchOk });
  assertEquals(sent.kind, "SENT");
  assertEquals(sent.messageId, "m1");
  const call = seen as unknown as { url: string; init: RequestInit };
  assertEquals(call.url, ENDPOINT);
  const headers = call.init.headers as Record<string, string>;
  const expected = await hmacHex(
    SECRET,
    `POST\n${EVA_MESSAGES_PATH}\n${headers["x-yatta-timestamp"]}\n${headers["x-yatta-nonce"]}\n${String(call.init.body)}`,
  );
  assertEquals(headers["x-yatta-signature"], expected);
  assertEquals(String(call.init.body), JSON.stringify(payload));

  const fetchDown = (async () => {
    throw new TypeError("rede");
  }) as unknown as typeof fetch;
  assertEquals((await sendEvaMessage(config, payload, { fetchImpl: fetchDown })).kind, "RETRY");

  const big = { text: "x".repeat(17 * 1024) };
  assertEquals((await sendEvaMessage(config, big, { fetchImpl: fetchOk })).kind, "REJECTED");
});
