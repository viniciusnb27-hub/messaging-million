import { createHmac } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import {
  createLeadIntakeHandler,
  createMetaLeadsHandler,
  adsSignalsPayload,
  formPayload,
  leadgenChanges,
  metaLeadPayload,
  originAllowed,
  verifyMetaSignature,
  type RpcClient,
} from "../../supabase/functions/_shared/lead-intake.ts";
import {
  isLogicalPublicRoute,
  requiresNoVerifyJwt,
} from "../../scripts/lib/edge-function-inventory.mjs";

const SITE = "https://mobimedical.com.br";
const source = {
  source_key: "mobimedical-site",
  enabled: true,
  allowed_origins: [SITE],
  whatsapp_number: "5541997264160",
  whatsapp_greeting: "Olá! Quero saber mais sobre a MobiMedical.",
};

function fakeClient(results: Record<string, unknown> = {}) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const client: RpcClient = {
    rpc(fn, args) {
      calls.push({ fn, args });
      const data = fn in results ? results[fn] : null;
      return Promise.resolve({ data, error: null });
    },
  };
  return { client, calls };
}

function post(body: unknown, origin = SITE) {
  return new Request("https://edge.test/functions/v1/lead-intake?source=mobimedical-site", {
    method: "POST",
    headers: { Origin: origin, "content-type": "application/json", "cf-connecting-ip": "1.2.3.4" },
    body: JSON.stringify(body),
  });
}

const validForm = {
  name: "Maria Souza",
  phone: "(41) 99999-0001",
  email: "maria@example.invalid",
  consent: true,
  consent_text: "Aceito receber contato da MobiMedical pelo WhatsApp.",
  consent_at: "2026-10-26T12:00:00.000Z",
  submission_id: "7d3c2b1a-0000-4000-8000-000000000001",
  utm_source: "instagram",
  utm_medium: "paid_social",
  utm_campaign: "mm-b2c-curitiba",
  page_url: "https://mobimedical.com.br/lp",
};

describe("lead-intake (formulário)", () => {
  it("aceita só origens cadastradas, nunca curinga", () => {
    expect(originAllowed(SITE, [SITE])).toBe(true);
    expect(originAllowed("https://evil.example", [SITE])).toBe(false);
    expect(originAllowed("http://mobimedical.com.br", ["http://mobimedical.com.br"])).toBe(false);
    expect(originAllowed(null, [SITE])).toBe(false);
  });

  it("mapeia campos, UTM e chave idempotente", () => {
    const payload = formPayload(validForm);
    expect(payload).toMatchObject({
      name: "Maria Souza",
      phone: "(41) 99999-0001",
      consent: true,
      external_key: "form:7d3c2b1a-0000-4000-8000-000000000001",
      utm_campaign: "mm-b2c-curitiba",
    });
    expect(payload).not.toHaveProperty("website");
  });

  it("envia ao banco com hash do IP e responde sem ids", async () => {
    const { client, calls } = fakeClient({
      eva_lead_intake_source_config: source,
      eva_lead_intake_submit: { accepted: true, lead_id: "secret-id", outcome: "created" },
    });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const response = await handler(post(validForm));
    expect(response.status).toBe(200);
    expect(response.headers.get("Access-Control-Allow-Origin")).toBe(SITE);
    expect(await response.json()).toEqual({ ok: true });
    const submit = calls.find((call) => call.fn === "eva_lead_intake_submit")!;
    expect(submit.args.p_capture_kind).toBe("form");
    expect(String(submit.args.p_ip_hash)).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(submit.args)).not.toContain("1.2.3.4");
  });

  it("repassa sinais de anúncio e o event_id do Pixel, sem mudar a resposta", async () => {
    const { client, calls } = fakeClient({
      eva_lead_intake_source_config: source,
      eva_lead_intake_submit: { accepted: true, lead_id: "lead-1", outcome: "created" },
    });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const response = await handler(
      post({
        ...validForm,
        fbp: "fb.1.1730000000000.123456789",
        fbc: "fb.1.1730000000000.AbCdEf123456",
        gclid: "Cj0KCQjwtest1234",
        ads_consent: true,
        ads_consent_version: "2026-10-27",
      }),
    );
    expect(await response.json()).toEqual({ ok: true });
    const signals = calls.find((call) => call.fn === "eva_lead_intake_ads_signals")!;
    expect(signals.args.p_lead_id).toBe("lead-1");
    expect(signals.args.p_payload).toMatchObject({
      fbp: "fb.1.1730000000000.123456789",
      ads_consent: true,
      ads_consent_version: "2026-10-27",
      event_id: "7d3c2b1a-0000-4000-8000-000000000001",
    });
    expect(adsSignalsPayload({ ...validForm, ads_consent_version: "x" })).toMatchObject({
      ads_consent: false,
      ads_consent_version: null,
    });
  });

  it("falha nos sinais de anúncio não derruba o lead", async () => {
    const client: RpcClient = {
      rpc(fn) {
        if (fn === "eva_lead_intake_ads_signals") return Promise.reject(new Error("boom"));
        const data =
          fn === "eva_lead_intake_source_config" ? source : { accepted: true, lead_id: "lead-1" };
        return Promise.resolve({ data, error: null });
      },
    };
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    expect((await handler(post(validForm))).status).toBe(200);
  });

  it("recusa origem estranha antes de gravar", async () => {
    const { client, calls } = fakeClient({ eva_lead_intake_source_config: source });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const response = await handler(post(validForm, "https://evil.example"));
    expect(response.status).toBe(403);
    expect(response.headers.get("Access-Control-Allow-Origin")).toBeNull();
    expect(calls.some((call) => call.fn === "eva_lead_intake_submit")).toBe(false);
  });

  it("honeypot preenchido finge sucesso e não grava", async () => {
    const { client, calls } = fakeClient({ eva_lead_intake_source_config: source });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const response = await handler(post({ ...validForm, website: "http://spam" }));
    expect(response.status).toBe(200);
    expect(calls.some((call) => call.fn === "eva_lead_intake_submit")).toBe(false);
  });

  it("flag desligada responde 503 e não grava", async () => {
    const { client, calls } = fakeClient({
      eva_lead_intake_source_config: { ...source, enabled: false },
    });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    expect((await handler(post(validForm))).status).toBe(503);
    expect(calls.some((call) => call.fn === "eva_lead_intake_submit")).toBe(false);
  });

  it("traduz códigos do banco (rate limit, consentimento)", async () => {
    for (const [code, status] of [
      ["rate_limited", 429],
      ["consent_required", 422],
      ["invalid_phone", 422],
    ] as const) {
      const { client } = fakeClient({
        eva_lead_intake_source_config: source,
        eva_lead_intake_submit: { accepted: false, code },
      });
      const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
      const response = await handler(post(validForm));
      expect(response.status).toBe(status);
      expect(await response.json()).toEqual({ ok: false, error: code });
    }
  });

  it("preflight CORS só para o domínio da fonte", async () => {
    const { client } = fakeClient({ eva_lead_intake_source_config: source });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const ok = await handler(
      new Request("https://edge.test/lead-intake?source=mobimedical-site", {
        method: "OPTIONS",
        headers: { Origin: SITE },
      }),
    );
    expect(ok.status).toBe(204);
    const denied = await handler(
      new Request("https://edge.test/lead-intake?source=mobimedical-site", {
        method: "OPTIONS",
        headers: { Origin: "https://evil.example" },
      }),
    );
    expect(denied.status).toBe(403);
  });

  it("link de WhatsApp grava a origem e redireciona com o código", async () => {
    const { client, calls } = fakeClient({
      eva_lead_intake_source_config: source,
      eva_lead_intake_whatsapp_ref_create: {
        accepted: true,
        code: "EVA-AB12CD",
        whatsapp_number: "5541997264160",
        text: "Olá! (código EVA-AB12CD)",
      },
    });
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const response = await handler(
      new Request(
        "https://edge.test/lead-intake?source=mobimedical-site&wa=1&utm_source=google&utm_medium=cpc&utm_campaign=mm",
      ),
    );
    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe(
      `https://wa.me/5541997264160?text=${encodeURIComponent("Olá! (código EVA-AB12CD)")}`,
    );
    const ref = calls.find((call) => call.fn === "eva_lead_intake_whatsapp_ref_create")!;
    expect(ref.args.p_payload).toMatchObject({ utm_source: "google", utm_campaign: "mm" });
  });

  it("fonte inválida é 404", async () => {
    const { client } = fakeClient();
    const handler = createLeadIntakeHandler({ client: () => client, log: vi.fn() });
    const response = await handler(new Request("https://edge.test/lead-intake?source=../x"));
    expect(response.status).toBe(404);
  });
});

describe("meta-leads-webhook", () => {
  const secret = "fixture-app-secret";
  const body = JSON.stringify({
    object: "page",
    entry: [
      {
        id: "111",
        changes: [
          {
            field: "leadgen",
            value: { leadgen_id: "999", page_id: "111", form_id: "222", created_time: 1761480000 },
          },
        ],
      },
    ],
  });
  const signature = `sha256=${createHmac("sha256", secret).update(body).digest("hex")}`;
  const details = {
    created_time: "2026-10-26T12:00:00+0000",
    form_id: "222",
    campaign_id: "333",
    ad_id: "444",
    field_data: [
      { name: "full_name", values: ["João Lima"] },
      { name: "phone_number", values: ["+5541999990002"] },
      { name: "email", values: ["joao@example.invalid"] },
    ],
  };

  it("confere a assinatura X-Hub-Signature-256", async () => {
    expect(await verifyMetaSignature(body, signature, secret)).toBe(true);
    expect(await verifyMetaSignature(body + " ", signature, secret)).toBe(false);
    expect(await verifyMetaSignature(body, "sha256=00", secret)).toBe(false);
    expect(await verifyMetaSignature(body, null, secret)).toBe(false);
  });

  it("verificação do webhook só com o token certo", async () => {
    const handler = createMetaLeadsHandler({
      client: () => null,
      verifyToken: "fixture-verify",
      appSecret: secret,
      fetchLead: vi.fn(),
      log: vi.fn(),
    });
    const ok = await handler(
      new Request(
        "https://edge.test/meta?hub.mode=subscribe&hub.verify_token=fixture-verify&hub.challenge=12345",
      ),
    );
    expect(ok.status).toBe(200);
    expect(await ok.text()).toBe("12345");
    const bad = await handler(
      new Request(
        "https://edge.test/meta?hub.mode=subscribe&hub.verify_token=wrong&hub.challenge=12345",
      ),
    );
    expect(bad.status).toBe(403);
  });

  it("mapeia o formulário do Meta para o mesmo lead", () => {
    const [change] = leadgenChanges(JSON.parse(body));
    expect(change.leadgen_id).toBe("999");
    expect(metaLeadPayload(change, details)).toMatchObject({
      name: "João Lima",
      phone: "+5541999990002",
      email: "joao@example.invalid",
      consent: true,
      external_key: "meta:999",
      meta_campaign_id: "333",
      utm_campaign: "333",
    });
    const declined = metaLeadPayload(change, {
      ...details,
      custom_disclaimer_responses: [{ checkbox_key: "c1", is_checked: false }],
    });
    expect(declined.consent).toBe(false);
  });

  it("assinatura inválida é 401 e nada é lido", async () => {
    const fetchLead = vi.fn();
    const { client, calls } = fakeClient();
    const handler = createMetaLeadsHandler({
      client: () => client,
      verifyToken: "v",
      appSecret: secret,
      fetchLead,
      log: vi.fn(),
    });
    const response = await handler(
      new Request("https://edge.test/meta", {
        method: "POST",
        headers: { "x-hub-signature-256": "sha256=" + "0".repeat(64) },
        body,
      }),
    );
    expect(response.status).toBe(401);
    expect(fetchLead).not.toHaveBeenCalled();
    expect(calls).toHaveLength(0);
  });

  it("lead válido entra pelo mesmo RPC, idempotente pelo leadgen_id", async () => {
    const { client, calls } = fakeClient({
      eva_lead_intake_meta_source: { source_key: "mobimedical-meta", enabled: true },
      eva_lead_intake_submit: { accepted: true, outcome: "created" },
    });
    const handler = createMetaLeadsHandler({
      client: () => client,
      verifyToken: "v",
      appSecret: secret,
      fetchLead: vi.fn().mockResolvedValue(details),
      log: vi.fn(),
    });
    const response = await handler(
      new Request("https://edge.test/meta", {
        method: "POST",
        headers: { "x-hub-signature-256": signature },
        body,
      }),
    );
    expect(response.status).toBe(200);
    const submit = calls.find((call) => call.fn === "eva_lead_intake_submit")!;
    expect(submit.args).toMatchObject({
      p_source_key: "mobimedical-meta",
      p_capture_kind: "meta_lead_ads",
      p_ip_hash: null,
    });
    expect((submit.args.p_payload as Record<string, unknown>).external_key).toBe("meta:999");
  });

  it("fonte desligada: não chama o Graph API", async () => {
    const fetchLead = vi.fn();
    const { client } = fakeClient({
      eva_lead_intake_meta_source: { source_key: "mobimedical-meta", enabled: false },
    });
    const handler = createMetaLeadsHandler({
      client: () => client,
      verifyToken: "v",
      appSecret: secret,
      fetchLead,
      log: vi.fn(),
    });
    const response = await handler(
      new Request("https://edge.test/meta", {
        method: "POST",
        headers: { "x-hub-signature-256": signature },
        body,
      }),
    );
    expect(response.status).toBe(200);
    expect(fetchLead).not.toHaveBeenCalled();
  });

  it("sem app secret responde 503", async () => {
    const handler = createMetaLeadsHandler({
      client: () => null,
      verifyToken: null,
      appSecret: null,
      fetchLead: vi.fn(),
      log: vi.fn(),
    });
    const response = await handler(new Request("https://edge.test/meta", { method: "POST", body }));
    expect(response.status).toBe(503);
  });
});

describe("inventário das Edges de captação", () => {
  it.each(["public_lead_form_rate_limited", "meta_hub_signature"])(
    "%s é rota pública aprovada sem JWT",
    (auth_mode) => {
      const entry = { auth_mode, verify_jwt: false };
      expect(isLogicalPublicRoute(entry)).toBe(true);
      expect(requiresNoVerifyJwt(entry)).toBe(true);
    },
  );
});
