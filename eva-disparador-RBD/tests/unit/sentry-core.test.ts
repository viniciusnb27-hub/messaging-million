import { describe, expect, it, vi } from "vitest";
import {
  buildSentryEvent,
  createSentryClient,
  parseSentryDsn,
  scrubText,
  scrubValue,
} from "../../supabase/functions/_shared/sentry-core";
import { captureEdgeFailure } from "../../supabase/functions/_shared/sentry";

const DSN = "https://abc123@o1.ingest.sentry.io/42";

function okFetch() {
  return vi.fn(async () => new Response(null, { status: 200 }));
}

describe("sentry core", () => {
  it("scrubs CPF, phone, e-mail, JWT and Bearer from text", () => {
    const text =
      "cpf 123.456.789-09 tel (11) 98765-4321 mail ana@x.com tok Bearer abcdefghijkl1234 jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abcd1234";
    const out = scrubText(text);
    expect(out).not.toMatch(/123\.456|98765|ana@|abcdefghijkl|eyJ/);
  });

  it("scrubs Meta, Google, Supabase, Asaas tokens and URL secret params", () => {
    const text = [
      "meta EAAGm0PX4ZCpsBAKzzzz1234",
      "google ya29.a0AfH6SMB-abc_123 refresh 1//0gAbC-dEf_123",
      "supabase sb_secret_abcDEF123_-x",
      "asaas $aact_YTU5YjRl-abc$def",
      "url https://x.io/cb?access_token=SEGREDO1&token=SEGREDO2&apikey=SEGREDO3&key=SEGREDO4&secret=SEGREDO5&ok=1",
    ].join(" ");
    const out = scrubText(text);
    expect(out).not.toMatch(/EAAGm0|ya29|0gAbC|sb_secret_|aact_|SEGREDO/);
    expect(out).toContain("access_token=[redacted]");
    expect(out).toContain("ok=1");
  });

  it("drops sensitive keys from objects", () => {
    const out = scrubValue({
      ok: "x",
      Authorization: "Bearer zzzzzzzzzz",
      cpf: "1",
      nested: { password: "p", keep: 1 },
    });
    expect(out).toEqual({ ok: "x", nested: { keep: 1 } });
  });

  it("parses DSN and refuses garbage", () => {
    expect(parseSentryDsn(DSN)).toMatchObject({ projectId: "42", publicKey: "abc123" });
    expect(parseSentryDsn("nope")).toBeNull();
    expect(parseSentryDsn(undefined)).toBeNull();
  });

  it("without DSN returns null client and never calls the flag", () => {
    const isFlagOn = vi.fn(async () => true);
    expect(
      createSentryClient({ dsn: "", release: "r", environment: "e", runtime: "edge", isFlagOn }),
    ).toBeNull();
    expect(isFlagOn).not.toHaveBeenCalled();
  });

  it("with DSN but flag off sends nothing", async () => {
    const fetchImpl = okFetch();
    const client = createSentryClient({
      dsn: DSN,
      release: "r",
      environment: "e",
      runtime: "edge",
      isFlagOn: async () => false,
      fetchImpl,
    })!;
    await client.captureException(new Error("boom"));
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("flag lookup failure counts as off", async () => {
    const fetchImpl = okFetch();
    const client = createSentryClient({
      dsn: DSN,
      release: "r",
      environment: "e",
      runtime: "edge",
      isFlagOn: async () => {
        throw new Error("down");
      },
      fetchImpl,
    })!;
    await client.captureException(new Error("boom"));
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("with DSN and flag on sends a scrubbed envelope with the release", async () => {
    const fetchImpl = okFetch();
    const client = createSentryClient({
      dsn: DSN,
      release: "sha-1",
      environment: "prod",
      runtime: "worker",
      isFlagOn: async () => true,
      fetchImpl,
    })!;
    await client.captureException(new Error("falhou para ana@x.com cpf 123.456.789-09"), {
      tags: { queue: "q", phone: "119" },
    });
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    const [url, init] = fetchImpl.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe(
      "https://o1.ingest.sentry.io/api/42/envelope/?sentry_key=abc123&sentry_version=7",
    );
    const body = String(init.body);
    expect(body).toContain('"release":"sha-1"');
    expect(body).toContain('"queue":"q"');
    expect(body).not.toMatch(/ana@|123\.456|"phone"/);
  });

  it("event never carries user, request or headers", () => {
    const event = buildSentryEvent(
      { release: "r", environment: "e", runtime: "edge" },
      new Error("x"),
    );
    expect(event).not.toHaveProperty("user");
    expect(event).not.toHaveProperty("request");
  });

  it("edge capture is a silent no-op without SENTRY_DSN", () => {
    const fetchSpy = vi.spyOn(globalThis, "fetch");
    captureEdgeFailure({ fn: "x", event: "e", reason: "r", status: 500 });
    expect(fetchSpy).not.toHaveBeenCalled();
    fetchSpy.mockRestore();
  });
});
