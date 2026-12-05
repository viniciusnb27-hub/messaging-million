import { createHmac } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  buildMediaPayload,
  buildTemplatePayload,
  classifyMetaFailure,
  createFakeOfficialWhatsAppProvider,
  createMetaCloudWhatsAppProvider,
  isCustomerServiceWindowOpen,
  listMetaTemplates,
  MetaCloudProviderError,
} from "../../supabase/functions/_shared/providers/whatsapp-meta-cloud";
import {
  parseMetaWebhook,
  verifyMetaSignature,
  verifyMetaSubscription,
} from "../../supabase/functions/_shared/providers/whatsapp-meta-cloud-webhook";
import {
  markAsRead,
  ProviderError,
  sendTemplate,
  sendText,
} from "../../supabase/functions/_shared/whatsappProvider";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

type Call = { url: string; init: RequestInit };

function fakeFetch(responses: Array<{ status: number; body: unknown }>) {
  const calls: Call[] = [];
  const fetch = async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    const next = responses.shift() ?? { status: 200, body: {} };
    return new Response(JSON.stringify(next.body), { status: next.status });
  };
  return { calls, fetch };
}

const silent = { logger: () => undefined };

describe("adaptador meta_cloud", () => {
  it("manda texto pela Cloud API com o token no cabeçalho", async () => {
    const { calls, fetch } = fakeFetch([
      {
        status: 200,
        body: { messages: [{ id: "wamid.1" }], contacts: [{ wa_id: "5511999990001" }] },
      },
    ]);
    const provider = createMetaCloudWhatsAppProvider({
      config: { accessToken: "token-teste", phoneNumberId: "1098765" },
      runtime: { fetch, ...silent },
    });
    await expect(provider.sendText("+55 (11) 99999-0001", "Olá")).resolves.toEqual({
      messageId: "wamid.1",
      waId: "5511999990001",
    });
    expect(calls[0].url).toBe("https://graph.facebook.com/v23.0/1098765/messages");
    expect((calls[0].init.headers as Record<string, string>).Authorization).toBe(
      "Bearer token-teste",
    );
    expect(JSON.parse(String(calls[0].init.body))).toEqual({
      messaging_product: "whatsapp",
      recipient_type: "individual",
      to: "5511999990001",
      type: "text",
      text: { preview_url: false, body: "Olá" },
    });
  });

  it("monta template aprovado com variáveis, cabeçalho e botão de código", () => {
    expect(
      buildTemplatePayload("5511999990001", {
        name: "cobranca_vencida",
        language: "pt_BR",
        headerParameters: [{ type: "text", text: "Maria" }],
        bodyParameters: [
          { type: "text", text: "R$ 49,90" },
          { type: "date_time", fallbackValue: "10/11/2026" },
        ],
        buttons: [{ subType: "url", index: 0, text: "abc123" }],
      }),
    ).toEqual({
      messaging_product: "whatsapp",
      recipient_type: "individual",
      to: "5511999990001",
      type: "template",
      template: {
        name: "cobranca_vencida",
        language: { code: "pt_BR" },
        components: [
          { type: "header", parameters: [{ type: "text", text: "Maria" }] },
          {
            type: "body",
            parameters: [
              { type: "text", text: "R$ 49,90" },
              { type: "date_time", date_time: { fallback_value: "10/11/2026" } },
            ],
          },
          {
            type: "button",
            sub_type: "url",
            index: "0",
            parameters: [{ type: "text", text: "abc123" }],
          },
        ],
      },
    });
    expect(() =>
      buildTemplatePayload("5511999990001", { name: "Nome Invalido", language: "pt_BR" }),
    ).toThrow(MetaCloudProviderError);
  });

  it("mídia: documento leva nome do arquivo, áudio não leva legenda", () => {
    expect(
      buildMediaPayload("5511999990001", {
        type: "document",
        link: "https://x/b.pdf",
        caption: "Boleto",
      }),
    ).toMatchObject({
      type: "document",
      document: { link: "https://x/b.pdf", caption: "Boleto", filename: "Boleto" },
    });
    expect(
      buildMediaPayload("5511999990001", { type: "audio", link: "https://x/a.ogg", caption: "x" }),
    ).toMatchObject({ type: "audio", audio: { link: "https://x/a.ogg" } });
  });

  it("marca como lida", async () => {
    const { calls, fetch } = fakeFetch([{ status: 200, body: { success: true } }]);
    const provider = createMetaCloudWhatsAppProvider({
      config: { accessToken: "t", phoneNumberId: "1098765" },
      runtime: { fetch, ...silent },
    });
    await provider.markAsRead("wamid.9");
    expect(JSON.parse(String(calls[0].init.body))).toEqual({
      messaging_product: "whatsapp",
      status: "read",
      message_id: "wamid.9",
    });
  });

  it("fora da janela de 24 horas a Meta recusa e o erro diz que precisa de template", async () => {
    const { fetch } = fakeFetch([
      { status: 400, body: { error: { code: 131047, message: "Re-engagement message" } } },
    ]);
    const provider = createMetaCloudWhatsAppProvider({
      config: { accessToken: "t", phoneNumberId: "1098765" },
      runtime: { fetch, ...silent },
    });
    await expect(provider.sendText("5511999990001", "oi")).rejects.toMatchObject({
      category: "window_closed",
      code: "janela_24h_fechada",
      outcome: "rejected",
    });
  });

  it("classifica os erros da Meta", () => {
    expect(classifyMetaFailure(401, 190)).toMatchObject({ category: "auth" });
    expect(classifyMetaFailure(400, 132001)).toMatchObject({ category: "template" });
    expect(classifyMetaFailure(429, 130429)).toMatchObject({
      category: "rate_limit",
      outcome: "retryable",
    });
    expect(classifyMetaFailure(400, 131026)).toMatchObject({ code: "destinatario_indisponivel" });
    expect(classifyMetaFailure(500, null)).toMatchObject({ category: "unavailable" });
  });

  it("janela de 24 horas", () => {
    const now = new Date("2026-10-26T12:00:00Z");
    expect(isCustomerServiceWindowOpen("2026-10-25T13:00:00Z", now)).toBe(true);
    expect(isCustomerServiceWindowOpen("2026-10-25T11:59:59Z", now)).toBe(false);
    expect(isCustomerServiceWindowOpen(null, now)).toBe(false);
  });

  it("lista templates de todas as páginas", async () => {
    const { calls, fetch } = fakeFetch([
      {
        status: 200,
        body: {
          data: [
            {
              id: "1",
              name: "codigo_acesso",
              language: "pt_BR",
              status: "APPROVED",
              category: "AUTHENTICATION",
              components: [{ type: "BODY", text: "Seu código é {{1}}." }],
            },
          ],
          paging: { cursors: { after: "c1" }, next: "https://graph.facebook.com/next" },
        },
      },
      {
        status: 200,
        body: {
          data: [
            {
              id: "2",
              name: "cobranca_vencida",
              language: "pt_BR",
              status: "REJECTED",
              category: "UTILITY",
              rejected_reason: "INVALID_FORMAT",
              components: [{ type: "BODY", text: "Olá {{1}}, sua fatura de {{2}} venceu." }],
            },
          ],
          paging: { cursors: { after: "c2" } },
        },
      },
    ]);
    const templates = await listMetaTemplates({
      accessToken: "t",
      wabaId: "2000001",
      runtime: { fetch, ...silent },
    });
    expect(calls).toHaveLength(2);
    expect(calls[1].url).toContain("after=c1");
    expect(templates.map((t) => [t.name, t.status, t.variablesCount])).toEqual([
      ["codigo_acesso", "APPROVED", 1],
      ["cobranca_vencida", "REJECTED", 2],
    ]);
  });

  it("implementação falsa guarda o envio e falha quando pedido", async () => {
    const fake = createFakeOfficialWhatsAppProvider();
    await fake.sendTemplate("5511999990001", { name: "codigo_acesso", language: "pt_BR" });
    expect(fake.sent[0]).toMatchObject({ kind: "template", to: "5511999990001" });
    fake.failNext(classifyMetaFailure(400, 131047));
    await expect(fake.sendText("5511999990001", "oi")).rejects.toBeInstanceOf(
      MetaCloudProviderError,
    );
  });
});

describe("webhook oficial", () => {
  const secret = "app-secret-teste";
  const sign = (body: string) =>
    `sha256=${createHmac("sha256", secret).update(body).digest("hex")}`;

  it("confere X-Hub-Signature-256 com o corpo cru", async () => {
    const body = JSON.stringify({ object: "whatsapp_business_account", entry: [] });
    await expect(verifyMetaSignature(body, sign(body), secret)).resolves.toBe(true);
    await expect(verifyMetaSignature(`${body} `, sign(body), secret)).resolves.toBe(false);
    await expect(verifyMetaSignature(body, sign(body), "outro")).resolves.toBe(false);
    await expect(verifyMetaSignature(body, null, secret)).resolves.toBe(false);
    await expect(verifyMetaSignature(body, sign(body), "")).resolves.toBe(false);
  });

  it("inscrição devolve o challenge só com o token certo", () => {
    const params = (token: string) =>
      new URLSearchParams({
        "hub.mode": "subscribe",
        "hub.verify_token": token,
        "hub.challenge": "123456",
      });
    expect(verifyMetaSubscription(params("verificar"), "verificar")).toBe("123456");
    expect(verifyMetaSubscription(params("errado"), "verificar")).toBeNull();
    expect(verifyMetaSubscription(params("verificar"), "")).toBeNull();
  });

  it("lê mensagens, status com preço, erros e status de template", () => {
    const parsed = parseMetaWebhook({
      object: "whatsapp_business_account",
      entry: [
        {
          id: "2000001",
          changes: [
            {
              field: "messages",
              value: {
                metadata: { phone_number_id: "1098765", display_phone_number: "5511999990000" },
                contacts: [{ wa_id: "5511999990001", profile: { name: "Maria" } }],
                messages: [
                  {
                    from: "5511999990001",
                    id: "wamid.in1",
                    timestamp: "1761480000",
                    type: "text",
                    text: { body: "Oi" },
                  },
                  {
                    from: "5511999990001",
                    id: "wamid.in2",
                    type: "image",
                    image: { id: "media-1", caption: "Comprovante" },
                  },
                  {
                    from: "5511999990001",
                    id: "wamid.in3",
                    type: "interactive",
                    interactive: { button_reply: { id: "b1", title: "Quero pagar" } },
                  },
                ],
                statuses: [
                  {
                    id: "wamid.out1",
                    status: "delivered",
                    recipient_id: "5511999990001",
                    conversation: { id: "conv-1", origin: { type: "utility" } },
                    pricing: { billable: true, pricing_model: "PMP", category: "utility" },
                  },
                  {
                    id: "wamid.out2",
                    status: "failed",
                    errors: [
                      { code: 131047, title: "Re-engagement message", message: "telefone 5511" },
                    ],
                  },
                ],
              },
            },
            {
              field: "message_template_status_update",
              value: {
                event: "approved",
                message_template_id: 123,
                message_template_name: "codigo_acesso",
                message_template_language: "pt_BR",
              },
            },
          ],
        },
      ],
    });
    expect(parsed.inbound.map((m) => [m.messageId, m.text, m.mediaType, m.contactName])).toEqual([
      ["wamid.in1", "Oi", null, "Maria"],
      ["wamid.in2", "Comprovante", "image", "Maria"],
      ["wamid.in3", "Quero pagar", null, "Maria"],
    ]);
    expect(parsed.statuses[0]).toMatchObject({
      messageId: "wamid.out1",
      status: "delivered",
      metaConversationId: "conv-1",
      pricing: { billable: true, category: "utility", pricingModel: "PMP" },
    });
    // Só código e título do erro: a mensagem pode trazer dado pessoal.
    expect(parsed.statuses[1].errors).toEqual([{ code: 131047, title: "Re-engagement message" }]);
    expect(parsed.templates).toEqual([
      {
        wabaId: "2000001",
        metaTemplateId: "123",
        name: "codigo_acesso",
        language: "pt_BR",
        status: "APPROVED",
        reason: null,
      },
    ]);
  });

  it("ignora payload de outro objeto", () => {
    expect(parseMetaWebhook({ object: "page", entry: [{}] }).inbound).toEqual([]);
  });

  it("webhook confere a assinatura antes de ler o corpo e respeita a flag", () => {
    const source = read("supabase/functions/whatsapp-cloud-webhook/index.ts");
    expect(source.indexOf("verifyMetaSignature(")).toBeLessThan(
      source.indexOf("JSON.parse(rawBody)"),
    );
    expect(source).toContain("if (!target?.enabled)");
    expect(source).toContain("dispatchInboundMessage(");
  });
});

describe("whatsappProvider com provider meta_cloud", () => {
  const device = {
    provider: "meta_cloud",
    instance_name: "1098765",
    api_url: "https://graph.facebook.com",
  };

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  it("sem o segredo do token, nada sai", async () => {
    vi.stubEnv("WHATSAPP_CLOUD_ACCESS_TOKEN", "");
    const fetchSpy = vi.fn();
    vi.stubGlobal("fetch", fetchSpy);
    await expect(sendText(device, "5511999990001", "oi")).rejects.toMatchObject({
      code: "official_number_not_configured",
    });
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("texto e template saem pelo mesmo contrato e marcam como lida", async () => {
    vi.stubEnv("WHATSAPP_CLOUD_ACCESS_TOKEN", "token-teste");
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    const fetchSpy = vi.fn(
      async () => new Response(JSON.stringify({ messages: [{ id: "wamid.ok" }] }), { status: 200 }),
    );
    vi.stubGlobal("fetch", fetchSpy);
    await expect(sendText(device, "5511999990001", "oi")).resolves.toMatchObject({
      ok: true,
      messageId: "wamid.ok",
    });
    await expect(
      sendTemplate(device, "5511999990001", { name: "codigo_acesso", language: "pt_BR" }),
    ).resolves.toMatchObject({ messageId: "wamid.ok" });
    await expect(markAsRead(device, "wamid.in")).resolves.toEqual({ marked: true });
    expect(fetchSpy).toHaveBeenCalledTimes(3);
  });

  it("erro da Meta vira ProviderError com a mesma classificação", async () => {
    vi.stubEnv("WHATSAPP_CLOUD_ACCESS_TOKEN", "token-teste");
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => new Response(JSON.stringify({ error: { code: 131047 } }), { status: 400 })),
    );
    const error = await sendText(device, "5511999990001", "oi").catch((e) => e);
    expect(error).toBeInstanceOf(ProviderError);
    expect(error).toMatchObject({ category: "validation", code: "janela_24h_fechada" });
  });

  it("template só pelo número oficial", async () => {
    await expect(
      sendTemplate({ provider: "uazapi", instance_name: "chip" }, "5511999990001", {
        name: "codigo_acesso",
        language: "pt_BR",
      }),
    ).rejects.toMatchObject({ code: "template_requires_official_number" });
    await expect(markAsRead({ provider: "uazapi", instance_name: "chip" }, "x")).resolves.toEqual({
      marked: false,
    });
  });
});

describe("número oficial fora do disparo em massa", () => {
  it("blast-processor e eva-queue pulam meta_cloud", () => {
    expect(read("supabase/functions/blast-processor/index.ts")).toContain(
      'if (device.provider === "meta_cloud") return null;',
    );
    expect(read("workers/eva-queue/src/handlers/blast-contact.ts")).toContain(
      'device.provider !== "meta_cloud"',
    );
  });
});
