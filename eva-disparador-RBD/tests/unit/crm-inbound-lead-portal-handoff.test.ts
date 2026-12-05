// @vitest-environment node
// crm-inbound-lead (20261031150000): with portal_handoff: true and a person lead, the answer
// gains portal_handoff { token, expires_at }; without it the answer is exactly the old one.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  issuePortalHandoff,
  newPortalHandoffToken,
  portalHandoffRequest,
  portalHandoffTokenHash,
  type PortalHandoffRpc,
} from "../../supabase/functions/_shared/crm-inbound-lead-portal-handoff.ts";

const source = readFileSync("supabase/functions/crm-inbound-lead/index.ts", "utf8");
const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const LEAD = "11111111-1111-4111-8111-111111111111";
const person = {
  portal_handoff: true,
  name: " Maria   da Silva ",
  canonicalPhone: "5541999998888",
  metadata: { audience: "pessoa" },
};

afterEach(() => vi.restoreAllMocks());

describe("crm-inbound-lead: who gets a portal handoff", () => {
  it("person or MEI from the site, with the flag, a name and a mobile", () => {
    expect(portalHandoffRequest(person)).toEqual({
      name: "Maria da Silva",
      phone: "5541999998888",
    });
    expect(portalHandoffRequest({ ...person, metadata: { audience: "mei" } })).not.toBeNull();
  });

  it.each([
    ["no flag", { ...person, portal_handoff: undefined }],
    ["flag false", { ...person, portal_handoff: false }],
    ["company", { ...person, metadata: { audience: "empresa" } }],
    ["NR-1", { ...person, metadata: { audience: "nr1" } }],
    ["city hall", { ...person, metadata: { audience: "prefeitura" } }],
    ["partner", { ...person, metadata: { audience: "parceiro" } }],
    ["no audience", { ...person, metadata: {} }],
    ["no name", { ...person, name: undefined }],
    ["name without letters", { ...person, name: "123 456" }],
    ["landline", { ...person, canonicalPhone: "554133334444" }],
    ["no phone", { ...person, canonicalPhone: null }],
    ["phone not canonical", { ...person, canonicalPhone: "41999998888" }],
  ])("%s: no handoff", (_label, input) => {
    expect(portalHandoffRequest(input)).toBeNull();
  });
});

describe("crm-inbound-lead: issuing the handoff", () => {
  it("a 32-byte base64url token, only its SHA-256 goes to the database", async () => {
    const calls: Array<Parameters<PortalHandoffRpc>> = [];
    const rpc: PortalHandoffRpc = async (fn, args) => {
      calls.push([fn, args]);
      return { data: { issued: true, expiresAt: "2030-01-01T00:30:00Z" }, error: null };
    };
    const handoff = await issuePortalHandoff(rpc, EMPRESA, LEAD, {
      name: "Maria da Silva",
      phone: "5541999998888",
    });
    expect(handoff?.token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(handoff?.expires_at).toBe("2030-01-01T00:30:00Z");
    expect(Object.keys(handoff ?? {})).toEqual(["token", "expires_at"]);
    expect(calls).toHaveLength(1);
    expect(calls[0][0]).toBe("eva_portal_handoff_issue");
    expect(calls[0][1]).toEqual({
      p_empresa_id: EMPRESA,
      p_lead_id: LEAD,
      p_token_sha256: createHash("sha256").update(handoff!.token).digest("hex"),
      p_display_name: "Maria da Silva",
      p_phone: "5541999998888",
    });
    expect(JSON.stringify(calls[0][1])).not.toContain(handoff!.token);
  });

  it("hash equals the patient BFF's hashBrowserToken (sha256 hex of the text)", async () => {
    const token = newPortalHandoffToken();
    expect(Buffer.from(token, "base64url")).toHaveLength(32);
    expect(await portalHandoffTokenHash(token)).toBe(
      createHash("sha256").update(token).digest("hex"),
    );
    expect(newPortalHandoffToken()).not.toBe(token);
  });

  it.each([
    ["database error", async () => ({ data: null, error: { code: "42501" } })],
    ["refused", async () => ({ data: { issued: false, reason: "NOT_ELIGIBLE" }, error: null })],
    ["odd answer", async () => ({ data: "x", error: null })],
    ["thrown", async () => Promise.reject(new Error("network"))],
  ])("%s: no handoff, a log without token, name or phone, and no throw", async (_label, answer) => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    let token = "";
    const rpc: PortalHandoffRpc = async (_fn, args) => {
      token = args.p_token_sha256;
      return answer() as Promise<{ data: unknown; error: unknown }>;
    };
    await expect(
      issuePortalHandoff(rpc, EMPRESA, LEAD, { name: "Maria da Silva", phone: "5541999998888" }),
    ).resolves.toBeNull();
    expect(warn).toHaveBeenCalledTimes(1);
    const logged = String(warn.mock.calls[0][0]);
    const parsed = JSON.parse(logged);
    expect(parsed.event).toBe("crm_inbound_lead_portal_handoff_not_issued");
    expect(parsed.code).toMatch(/^crm_inbound_lead_portal_handoff_[a-z_]+$/);
    expect(parsed.message).toMatch(/^Não emiti a passagem/);
    expect(parsed.context).toEqual({ lead_id: LEAD });
    expect(logged).not.toContain("5541999998888");
    expect(logged).not.toContain("Maria");
    expect(token && logged.includes(token)).toBeFalsy();
  });
});

describe("crm-inbound-lead: wiring in the Edge", () => {
  it("accepts portal_handoff only as a boolean in the payload", () => {
    expect(source).toContain("portal_handoff: z.boolean().optional(),");
  });

  it("without a handoff the response is the very same object as before", () => {
    expect(source).toContain(
      "return handoff ? { ...(body as Record<string, unknown>), portal_handoff: handoff } : body;",
    );
    expect(source).toMatch(/if \(!request \|\| typeof leadId !== "string"[^\n]*\n\s*return body;/);
  });

  it("the stored answer (idempotent replay) never has the token", () => {
    expect(source).toContain("response_body: result,");
    const stored = source.indexOf("response_body: result,");
    const answered = source.indexOf(
      "return response(wasCreated ? 201 : 200, await withPortalHandoff(db, empresaId, input, result));",
    );
    expect(stored).toBeGreaterThan(0);
    expect(answered).toBeGreaterThan(stored);
    expect(source).toContain(
      "return response(200, await withPortalHandoff(db, empresaId, input, previous.response_body));",
    );
  });

  it("the handoff is asked only after the request is recorded as completed", () => {
    const completed = source.indexOf('status: "completed",');
    const issued = source.indexOf("await withPortalHandoff(db, empresaId, input, result)");
    expect(completed).toBeGreaterThan(0);
    expect(issued).toBeGreaterThan(completed);
  });

  it("the Edge never logs the handoff", () => {
    expect(source).not.toMatch(/console\.[a-z]+\([^)]*portal_handoff/);
    expect(source).not.toMatch(/console\.[a-z]+\([^)]*token/);
  });
});
