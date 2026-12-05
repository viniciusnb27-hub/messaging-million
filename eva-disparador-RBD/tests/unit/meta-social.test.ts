import { createHmac } from "node:crypto";
import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  constantTimeEqual,
  contactFromText,
  createMetaSocialHandler,
  dmInboundBody,
  messagingEvents,
  signInbound,
  socialLeadPayload,
  type MetaSocialDeps,
} from "../../supabase/functions/_shared/meta-social";
import { leadgenChanges } from "../../supabase/functions/_shared/lead-intake";

const SECRET = "fixture-social-secret";
const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const sign = (body: string) => `sha256=${createHmac("sha256", SECRET).update(body).digest("hex")}`;

const dmPayload = (text: string, extra: Record<string, unknown> = {}) => ({
  object: "instagram",
  entry: [
    {
      id: "17841400000000001",
      messaging: [
        {
          sender: { id: "9001" },
          recipient: { id: "17841400000000001" },
          message: { mid: "mid.1", text, ...extra },
        },
      ],
    },
  ],
});

const leadPayload = {
  object: "page",
  entry: [
    {
      id: "111",
      changes: [{ field: "leadgen", value: { leadgen_id: "999", page_id: "111", form_id: "222" } }],
    },
  ],
};

function deps(over: Partial<MetaSocialDeps> = {}): MetaSocialDeps {
  return {
    gate: vi.fn(async () => ({ enabled: true, source_key: "meta-mobi", empresa_id: EMPRESA })),
    client: () => ({ rpc: vi.fn(async () => ({ data: { accepted: true }, error: null })) }),
    verifyToken: "fixture-verify",
    appSecret: SECRET,
    fetchLead: vi.fn(async () => ({
      form_id: "222",
      campaign_id: "333",
      ad_id: "444",
      platform: "ig",
      field_data: [
        { name: "full_name", values: ["Ana Souza"] },
        { name: "phone_number", values: ["+5541999990002"] },
      ],
    })),
    postInbound: vi.fn(async () => 201),
    dmAllow: vi.fn(async () => true),
    log: vi.fn(),
    ...over,
  };
}

const post = (body: unknown, signature?: string) => {
  const raw = JSON.stringify(body);
  return new Request("https://edge.test/meta-social", {
    method: "POST",
    headers: { "x-hub-signature-256": signature ?? sign(raw) },
    body: raw,
  });
};

const verifyUrl = (token: string) =>
  `https://edge.test/m?hub.mode=subscribe&hub.verify_token=${token}&hub.challenge=777`;

describe("meta-social-webhook: flag desligada", () => {
  it("responde 404 em GET e POST sem conferir assinatura nem chamar nada", async () => {
    const d = deps({ gate: vi.fn(async () => ({ enabled: false })) });
    const handler = createMetaSocialHandler(d);
    expect((await handler(new Request(verifyUrl("fixture-verify")))).status).toBe(404);
    const res = await handler(post(dmPayload("meu zap 41 99999-0002"), "sha256=invalida"));
    expect(res.status).toBe(404);
    expect(d.postInbound).not.toHaveBeenCalled();
    expect(d.fetchLead).not.toHaveBeenCalled();
  });

  it("banco indisponível responde 503, nunca 200", async () => {
    const handler = createMetaSocialHandler(deps({ gate: vi.fn(async () => null) }));
    expect((await handler(post(leadPayload))).status).toBe(503);
  });
});

describe("meta-social-webhook: flag ligada", () => {
  it("verificação só com o token certo", async () => {
    const handler = createMetaSocialHandler(deps());
    const ok = await handler(new Request(verifyUrl("fixture-verify")));
    expect(ok.status).toBe(200);
    expect(await ok.text()).toBe("777");
    expect((await handler(new Request(verifyUrl("errado")))).status).toBe(403);
  });

  it("assinatura inválida recusa com 401", async () => {
    const handler = createMetaSocialHandler(deps());
    expect((await handler(post(leadPayload, "sha256=" + "0".repeat(64)))).status).toBe(401);
  });

  it("Lead Ads do Instagram entra por eva_lead_intake_submit com origem instagram/paid_social", async () => {
    const rpc = vi.fn(async (_fn: string, _args: Record<string, unknown>) => ({
      data: { accepted: true },
      error: null,
    }));
    const handler = createMetaSocialHandler(deps({ client: () => ({ rpc }) }));
    expect((await handler(post(leadPayload))).status).toBe(200);
    const [fn, args] = rpc.mock.calls[0];
    expect(fn).toBe("eva_lead_intake_submit");
    expect(args).toMatchObject({ p_source_key: "meta-mobi", p_capture_kind: "meta_lead_ads" });
    expect(args.p_payload).toMatchObject({
      utm_source: "instagram",
      utm_medium: "paid_social",
      utm_campaign: "333",
      utm_content: "444",
      external_key: "meta:999",
      phone: "+5541999990002",
    });
  });

  it("Lead Ads do Facebook e o orgânico têm origem própria", () => {
    const [change] = leadgenChanges(leadPayload);
    expect(socialLeadPayload(change, { platform: "fb", field_data: [] })).toMatchObject({
      utm_source: "facebook",
      utm_medium: "paid_social",
    });
    expect(socialLeadPayload(change, { platform: "ig", is_organic: true })).toMatchObject({
      utm_source: "instagram",
      utm_medium: "organic_social",
    });
  });

  it("DM com telefone vira lead pelo crm-inbound-lead com source e UTM do Instagram", async () => {
    const d = deps();
    const res = await createMetaSocialHandler(d)(post(dmPayload("Oi! Meu zap é (41) 99999-0002")));
    expect(res.status).toBe(200);
    expect(d.postInbound).toHaveBeenCalledWith(EMPRESA, "metadm:mid.1", {
      external_id: "meta-dm:instagram:9001",
      phone: "5541999990002",
      source: "instagram_dm",
      tags: ["instagram", "contato_nao_confirmado"],
      preferences: { whatsapp: "unknown" },
      metadata: {
        utm_source: "instagram",
        utm_medium: "dm",
        meta_page_id: "17841400000000001",
        meta_sender_id: "9001",
        meta_mid: "mid.1",
        contact_confirmed: false,
        contact_source: "dm_text",
      },
    });
  });

  it("DM de anúncio click-to-message leva ad_id e ref como UTM pago", () => {
    const [event] = messagingEvents(
      dmPayload("a@b.com", { referral: { ad_id: "555", ref: "camp-x" } }),
    );
    const body = dmInboundBody(event, { email: "a@b.com" });
    expect(body.email).toBe("a@b.com");
    expect(body.metadata).toMatchObject({
      utm_medium: "paid_social",
      utm_campaign: "camp-x",
      utm_content: "555",
    });
  });

  it("DM sem telefone nem e-mail não cria lead e não é erro", async () => {
    const d = deps();
    const res = await createMetaSocialHandler(d)(post(dmPayload("quero saber o preço")));
    expect(res.status).toBe(200);
    expect(d.postInbound).not.toHaveBeenCalled();
  });

  it("eco das nossas mensagens e fonte não configurada são ignorados", async () => {
    expect(messagingEvents(dmPayload("41 99999-0002", { is_echo: true }))).toEqual([]);
    const d = deps({
      gate: vi.fn(async (ids) => (ids ? { enabled: false } : { enabled: true })),
    });
    const res = await createMetaSocialHandler(d)(post(dmPayload("41 99999-0002")));
    expect(res.status).toBe(200);
    expect(d.postInbound).not.toHaveBeenCalled();
  });

  it("falha temporária do inbound pede reenvio ao Meta; recusa de regra não", async () => {
    const temporary = deps({ postInbound: vi.fn(async () => 503) });
    expect(
      (await createMetaSocialHandler(temporary)(post(dmPayload("41 99999-0002")))).status,
    ).toBe(500);
    const refused = deps({ postInbound: vi.fn(async () => 422) });
    expect((await createMetaSocialHandler(refused)(post(dmPayload("41 99999-0002")))).status).toBe(
      200,
    );
  });
});

describe("meta-social: limites e cache", () => {
  it("passou do limite diário do remetente: não cria lead", async () => {
    const d = deps({ dmAllow: vi.fn(async () => false) });
    const res = await createMetaSocialHandler(d)(post(dmPayload("41 99999-0002")));
    expect(res.status).toBe(200);
    expect(d.dmAllow).toHaveBeenCalledWith(EMPRESA, "9001");
    expect(d.postInbound).not.toHaveBeenCalled();
  });

  it("corpo declarado acima de 256 KB é recusado antes de ler", async () => {
    const req = new Request("https://edge.test/m", {
      method: "POST",
      headers: { "content-length": String(300 * 1024), "x-hub-signature-256": "sha256=x" },
      body: "{}",
    });
    expect((await createMetaSocialHandler(deps())(req)).status).toBe(413);
  });

  it("gate geral fica em cache por 60 s", async () => {
    let clock = 1_000;
    const gate = vi.fn(async () => ({ enabled: false }));
    const handler = createMetaSocialHandler(deps({ gate, now: () => clock }));
    await handler(post(leadPayload));
    await handler(post(leadPayload));
    expect(gate).toHaveBeenCalledTimes(1);
    clock += 61_000;
    await handler(post(leadPayload));
    expect(gate).toHaveBeenCalledTimes(2);
  });

  it("comparação de token em tempo constante", () => {
    expect(constantTimeEqual("abc", "abc")).toBe(true);
    expect(constantTimeEqual("abc", "abd")).toBe(false);
    expect(constantTimeEqual("abc", "abcd")).toBe(false);
  });

  it("migration: página em duas empresas é recusada, sem cadastro duplicado, limite com hash", () => {
    const sql = readFileSync(
      "supabase/migrations/20261031237600_eva_meta_social_inbound.sql",
      "utf8",
    );
    expect(sql).toContain("count(distinct empresa_id)");
    expect(sql).toContain("meta_page_id_em_outra_empresa");
    expect(sql).toContain("eva_meta_social_dm_allow");
    expect(sql).toContain("'sha256'");
    const ads = readFileSync(
      "supabase/migrations/20261031237500_eva_ads_cliente_ativo.sql",
      "utf8",
    );
    expect(ads).toContain("o.updated_at>e.occurred_at");
    expect(ads).toContain("SYSTEM_RECONCILIATION");
  });
});

describe("meta-social: contato, assinatura e configuração", () => {
  it("extrai telefone BR canônico e e-mail do texto", () => {
    expect(contactFromText("fala no +55 (41) 99999-0002 ou Ana@Exemplo.com")).toEqual({
      phone: "5541999990002",
      email: "ana@exemplo.com",
    });
    expect(contactFromText("sem contato aqui, 2026")).toEqual({});
  });

  it("assina como o crm-inbound-lead confere: HMAC(timestamp.corpo)", async () => {
    const raw = '{"a":1}';
    const expected = createHmac("sha256", "k").update(`123.${raw}`).digest("hex");
    expect(await signInbound("k", "123", raw)).toBe(expected);
  });

  it("função fica sem JWT e a flag nasce desligada, gate só para service_role", () => {
    expect(readFileSync("supabase/config.toml", "utf8")).toMatch(
      /\[functions\.meta-social-webhook\]\s*\nverify_jwt = false/,
    );
    const sql = readFileSync(
      "supabase/migrations/20261031237600_eva_meta_social_inbound.sql",
      "utf8",
    );
    expect(sql).toContain("'eva.meta_social_inbound', false");
    expect(sql).toContain(
      "grant execute on function public.eva_meta_social_gate(text[]) to service_role",
    );
    expect(sql).not.toMatch(/to (anon|authenticated)/);
  });
});
