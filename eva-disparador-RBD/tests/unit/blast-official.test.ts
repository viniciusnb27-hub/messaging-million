import { describe, expect, it, vi } from "vitest";

vi.mock("https://esm.sh/zod@4.4.3", async () => await import("zod"));

const official = await import("../../supabase/functions/_shared/blastOfficial");
const mm = await import("../../supabase/functions/_shared/providers/messaging-million");

const CAMPAIGN = "6f1c7f0e-8a3b-4d2a-9a51-1c2d3e4f5a6b";
const TEMPLATE_ID = "0a8e7c1b-2d3f-4a5b-8c6d-7e8f9a0b1c2d";
const DEVICE_A = "11111111-1111-4111-8111-111111111111";
const DEVICE_B = "22222222-2222-4222-8222-222222222222";

function rawConfig(overrides: Record<string, unknown> = {}) {
  return {
    campaignId: CAMPAIGN,
    channel: "meta_official",
    enabled: true,
    variables: [
      { source: "primeiro_nome", fallback: "tudo bem" },
      { source: "fixed", value: "MobiMedical" },
    ],
    template: {
      id: TEMPLATE_ID,
      empresaId: "e",
      wabaId: "200000001",
      name: "oferta_telemedicina",
      language: "pt_BR",
      category: "MARKETING",
      status: "APPROVED",
      variablesCount: 2,
    },
    senders: [
      { deviceId: DEVICE_A, phoneNumberId: "100000001", wabaId: "200000001", bmKey: "yatta" },
      { deviceId: DEVICE_B, phoneNumberId: "100000002", wabaId: "200000001", bmKey: "yatta" },
    ],
    ...overrides,
  };
}

describe("readOfficialConfig", () => {
  it("accepts a complete configuration", () => {
    const read = official.readOfficialConfig(rawConfig());
    expect(read.ok).toBe(true);
  });

  it.each([
    [{ enabled: false }, "flag_disabled"],
    [{ template: null }, "template_missing"],
    [{ template: { ...rawConfig().template, status: "PAUSED" } }, "template_not_approved"],
    [{ variables: [] }, "variables_mismatch"],
    [{ senders: [] }, "no_senders"],
    [{ variables: [{ source: "cpf", fallback: "x" }] }, "config_invalid"],
  ])("explains why the campaign cannot send (%o)", (overrides, problem) => {
    const read = official.readOfficialConfig(rawConfig(overrides));
    expect(read).toEqual({ ok: false, problem });
    expect(official.officialProblemMessage(problem as never)).toMatch(/[a-zà-ú]/);
  });
});

describe("buildOfficialTemplate", () => {
  const config = (() => {
    const read = official.readOfficialConfig(rawConfig());
    if (!read.ok) throw new Error("fixture");
    return read.config;
  })();

  it("fills body variables from the contact", () => {
    expect(
      official.buildOfficialTemplate(config, {
        name: "Maria Souza",
        metadata: null,
        firstName: "Maria",
      }),
    ).toEqual({
      name: "oferta_telemedicina",
      language: { code: "pt_BR" },
      components: [
        {
          type: "body",
          parameters: [
            { type: "text", text: "Maria" },
            { type: "text", text: "MobiMedical" },
          ],
        },
      ],
    });
  });

  it("uses the fallback when the data is missing and strips line breaks", () => {
    const template = official.buildOfficialTemplate(config, {
      name: null,
      metadata: null,
      firstName: null,
    });
    expect(template.components?.[0]).toMatchObject({
      parameters: [{ text: "tudo bem" }, { text: "MobiMedical" }],
    });
    expect(official.sanitizeTemplateText("a\n\tb    c")).toBe("a b c");
  });

  it("reads company fields from the contact metadata", () => {
    expect(
      official.resolveVariable(
        { source: "nome_fantasia", fallback: "sua empresa" },
        { name: null, metadata: { nome_fantasia: "Padaria Sol" }, firstName: null },
      ),
    ).toBe("Padaria Sol");
  });
});

describe("sender, recipient and deadline", () => {
  const read = official.readOfficialConfig(rawConfig());
  const senders = read.ok ? read.config.senders : [];

  it("keeps the same number for the same contact", () => {
    const first = official.pickOfficialSender(senders, "contact-1");
    expect(official.pickOfficialSender(senders, "contact-1")).toBe(first);
  });

  it("spreads contacts across numbers", () => {
    const used = new Set(
      Array.from(
        { length: 40 },
        (_, index) => official.pickOfficialSender(senders, `contact-${index}`).deviceId,
      ),
    );
    expect(used.size).toBe(2);
  });

  it("formats E.164 with plus sign", () => {
    expect(official.officialRecipient("5511999990001")).toBe("+5511999990001");
    expect(official.officialRecipient("123")).toBeNull();
  });

  it("expires at 20h in Brasília on the same day", () => {
    expect(official.officialExpiresAt(new Date("2026-12-05T13:00:00Z"))).toBe(
      "2026-12-05T23:00:00.000Z",
    );
    // 22h UTC do dia 5 ainda é dia 5 em Brasília (19h).
    expect(official.officialExpiresAt(new Date("2026-12-05T22:00:00Z"))).toBe(
      "2026-12-05T23:00:00.000Z",
    );
  });
});

describe("Messaging Million adapter", () => {
  const config = (fetchImpl: typeof fetch) => ({
    baseUrl: "https://mm.example.test",
    apiKey: "test-key",
    fetchImpl,
  });
  const input = {
    campaignId: "eva-blast:c",
    senderId: "100000001",
    template: { name: "t", language: { code: "pt_BR" } },
    expiresAt: "2026-12-05T23:00:00.000Z",
    recipients: [{ phone: "+5511999990001", consentReference: "eva-blast-contact:1" }],
  };

  it("sends the API key and returns the queued id", async () => {
    const calls: Array<{ url: string; init: RequestInit }> = [];
    const fetchImpl = (async (url: string, init: RequestInit) => {
      calls.push({ url, init });
      return new Response(
        JSON.stringify({ messageIds: ["9b2f3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"], requested: 1 }),
        { status: 202 },
      );
    }) as unknown as typeof fetch;
    await expect(mm.enqueueOfficialMessages(config(fetchImpl), input)).resolves.toEqual({
      kind: "queued",
      messageIds: ["9b2f3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c8d"],
    });
    expect(calls[0].url).toBe("https://mm.example.test/v1/messages");
    expect((calls[0].init.headers as Record<string, string>)["X-API-Key"]).toBe("test-key");
    expect(JSON.parse(String(calls[0].init.body))).toMatchObject({ senderId: "100000001" });
  });

  it.each([
    [400, "rejected"],
    [409, "rejected"],
    [401, "unauthorized"],
    [422, "sender_not_ready"],
    [503, "unavailable"],
  ])("classifies HTTP %i as %s", async (status, kind) => {
    const fetchImpl = (async () =>
      new Response(JSON.stringify({ error: "x" }), { status })) as unknown as typeof fetch;
    await expect(mm.enqueueOfficialMessages(config(fetchImpl), input)).resolves.toMatchObject({
      kind,
    });
  });

  it("treats a network failure as unavailable (safe to repeat)", async () => {
    const fetchImpl = (async () => {
      throw new TypeError("network");
    }) as unknown as typeof fetch;
    await expect(mm.enqueueOfficialMessages(config(fetchImpl), input)).resolves.toEqual({
      kind: "unavailable",
      status: null,
    });
  });

  it("preserves an idempotency conflict for the processor to retain delivery uncertainty", async () => {
    const fetchImpl: typeof fetch = async () =>
      new Response(JSON.stringify({ error: "idempotency_conflict" }), { status: 409 });
    await expect(mm.enqueueOfficialMessages(config(fetchImpl), input)).resolves.toEqual({
      kind: "rejected",
      status: 409,
      code: "idempotency_conflict",
    });
  });

  it("requires https outside localhost", () => {
    expect(() =>
      mm.messagingMillionConfigFromEnv((name) =>
        name === "MESSAGING_MILLION_URL" ? "http://mm.example.test" : "key",
      ),
    ).toThrow();
    expect(mm.messagingMillionConfigFromEnv(() => undefined)).toBeNull();
  });

  it("maps Messaging Million states to the contact status", () => {
    expect(mm.officialStatusFromMessagingMillion("RETRY")).toBe("queued");
    expect(mm.officialStatusFromMessagingMillion("DELIVERED")).toBe("delivered");
    expect(mm.officialStatusFromMessagingMillion("EXPIRED")).toBe("expired");
    expect(mm.officialStatusFromMessagingMillion("other")).toBeNull();
  });
});
