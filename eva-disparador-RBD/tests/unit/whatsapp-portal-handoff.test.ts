// @vitest-environment node
// process-message (flag eva.portal_handoff_whatsapp, DESLIGADA): o link do portal mandado no
// WhatsApp leva a passagem de uso único do #996. Flag desligada ou qualquer falha: null, e o
// process-message manda o link de hoje.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  issueWhatsAppPortalHandoffLink,
  PORTAL_HANDOFF_WHATSAPP_FLAG,
  portalHandoffWhatsAppFlagOn,
  type WhatsAppPortalHandoffDeps,
} from "../../supabase/functions/_shared/whatsapp-portal-handoff.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const CONVERSA = "22222222-2222-4222-8222-222222222222";
const LEAD = "11111111-1111-4111-8111-111111111111";
const PHONE = "5541999998888";
const ORIGIN = "https://portal.example.test";
const input = {
  empresaId: EMPRESA,
  conversationId: CONVERSA,
  canonicalPhone: PHONE,
  conversationName: "Maria WhatsApp",
  origin: ORIGIN,
};

function flagStatus(enabled: boolean) {
  return {
    empresaId: EMPRESA,
    flags: [
      { flagKey: "eva.outra", enabled: true },
      { flagKey: PORTAL_HANDOFF_WHATSAPP_FLAG, enabled },
    ],
  };
}

function deps(
  opts: {
    flag?: boolean;
    flagError?: boolean;
    lead?: { id: string; contact_name: string | null } | null;
    issue?: { data: unknown; error: unknown } | "throw";
  } = {},
) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const logs: Array<{ event: string; fields: Record<string, unknown> }> = [];
  const d: WhatsAppPortalHandoffDeps = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      if (fn === "eva_admin_feature_flag_status") {
        return opts.flagError
          ? { data: null, error: { message: "boom" } }
          : { data: flagStatus(opts.flag ?? true), error: null };
      }
      if (opts.issue === "throw") throw new Error("rede");
      return (
        opts.issue ?? { data: { issued: true, expiresAt: "2026-10-28T23:30:00Z" }, error: null }
      );
    },
    findLead: async () =>
      opts.lead === undefined ? { id: LEAD, contact_name: "  Maria   da Silva " } : opts.lead,
    log: (event, fields) => logs.push({ event, fields }),
  };
  return { d, calls, logs };
}

afterEach(() => vi.restoreAllMocks());

describe("flag eva.portal_handoff_whatsapp", () => {
  it("lê só a própria flag e falha fechada", () => {
    expect(portalHandoffWhatsAppFlagOn(flagStatus(true))).toBe(true);
    expect(portalHandoffWhatsAppFlagOn(flagStatus(false))).toBe(false);
    expect(portalHandoffWhatsAppFlagOn({ flags: [{ flagKey: "eva.outra", enabled: true }] })).toBe(
      false,
    );
    expect(portalHandoffWhatsAppFlagOn(null)).toBe(false);
    expect(portalHandoffWhatsAppFlagOn({ flags: "x" })).toBe(false);
  });

  it("desligada: não emite nada, não procura lead e devolve null", async () => {
    const { d, calls, logs } = deps({ flag: false });
    const findLead = vi.spyOn(d, "findLead");
    expect(await issueWhatsAppPortalHandoffLink(d, input)).toBeNull();
    expect(calls.map((c) => c.fn)).toEqual(["eva_admin_feature_flag_status"]);
    expect(findLead).not.toHaveBeenCalled();
    expect(logs).toEqual([]);
  });

  it("erro ao ler a flag ou conversa sem empresa: null, sem emitir", async () => {
    const a = deps({ flagError: true });
    expect(await issueWhatsAppPortalHandoffLink(a.d, input)).toBeNull();
    expect(a.calls.map((c) => c.fn)).toEqual(["eva_admin_feature_flag_status"]);
    const b = deps();
    expect(await issueWhatsAppPortalHandoffLink(b.d, { ...input, empresaId: null })).toBeNull();
    expect(b.calls).toEqual([]);
  });
});

describe("flag ligada", () => {
  it("emite a passagem do lead da conversa e devolve /login?cadastro=1#h=<token>", async () => {
    const { d, calls, logs } = deps();
    const link = await issueWhatsAppPortalHandoffLink(d, input);
    const match = /^https:\/\/portal\.example\.test\/login\?cadastro=1#h=([A-Za-z0-9_-]{43})$/.exec(
      link ?? "",
    );
    expect(match).not.toBeNull();
    const issue = calls.find((c) => c.fn === "eva_portal_handoff_issue");
    expect(issue?.args).toEqual({
      p_empresa_id: EMPRESA,
      p_lead_id: LEAD,
      p_token_sha256: createHash("sha256").update(match![1]).digest("hex"),
      p_display_name: "Maria da Silva",
      p_phone: PHONE,
    });
    // Nunca loga token, nome nem telefone.
    const logged = JSON.stringify(logs);
    expect(logged).not.toContain(match![1]);
    expect(logged).not.toContain("Maria");
    expect(logged).not.toContain(PHONE);
    expect(logs.map((l) => l.event)).toEqual(["whatsapp_portal_handoff_issued"]);
  });

  it("lead sem nome usa o nome da conversa", async () => {
    const { d, calls } = deps({ lead: { id: LEAD, contact_name: "  " } });
    expect(await issueWhatsAppPortalHandoffLink(d, input)).not.toBeNull();
    expect(calls.find((c) => c.fn === "eva_portal_handoff_issue")?.args.p_display_name).toBe(
      "Maria WhatsApp",
    );
  });

  it.each([
    ["sem lead", { lead: null }, input, "no_lead"],
    [
      "sem nome",
      { lead: { id: LEAD, contact_name: "12" } },
      { ...input, conversationName: null },
      "no_name",
    ],
    ["fixo", {}, { ...input, canonicalPhone: "554133334444" }, "phone_not_mobile"],
    ["sem telefone", {}, { ...input, canonicalPhone: null }, "phone_not_mobile"],
    [
      "banco recusa",
      { issue: { data: { issued: false, reason: "NOT_ELIGIBLE" }, error: null } },
      input,
      "not_issued",
    ],
    ["erro do banco", { issue: { data: null, error: { message: "x" } } }, input, "not_issued"],
    ["exceção na emissão", { issue: "throw" as const }, input, "not_issued"],
  ])("%s: null (link de hoje), sem dados pessoais no log", async (_label, opts, inp, reason) => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const { d, logs } = deps(opts);
    expect(await issueWhatsAppPortalHandoffLink(d, inp)).toBeNull();
    expect(logs).toEqual([
      { event: "whatsapp_portal_handoff_skipped", fields: { conversation_id: CONVERSA, reason } },
    ]);
    const all = JSON.stringify(logs) + JSON.stringify(warn.mock.calls);
    expect(all).not.toContain("Maria");
    expect(all).not.toContain(PHONE);
  });

  it("findLead que lança: null, nunca derruba a resposta", async () => {
    const { d, logs } = deps();
    d.findLead = async () => {
      throw new Error("db");
    };
    expect(await issueWhatsAppPortalHandoffLink(d, input)).toBeNull();
    expect(logs.at(-1)?.fields.reason).toBe("exception");
  });
});

describe("process-message: ligação", () => {
  const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
  it("tenta a passagem antes do link de hoje e cai nele em qualquer null", () => {
    expect(source).toContain(
      "const portalLink = chatStart ? null : (handoffLink ?? (await issuePortalLink()));",
    );
    const block = source.slice(
      source.indexOf("patientRegistrationHandoff.requested && !shouldTransfer"),
      source.indexOf("const portalLink = chatStart ? null : (handoffLink"),
    );
    expect(block).toContain("issueWhatsAppPortalHandoffLink(");
    expect(block).toContain('.eq("empresa_id", empresaId)');
  });
});
