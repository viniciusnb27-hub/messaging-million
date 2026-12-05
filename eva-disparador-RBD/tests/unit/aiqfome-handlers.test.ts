// @vitest-environment node
import { describe, expect, it, vi } from "vitest";
import {
  AIQFOME_MAX_REQUEST_BYTES,
  createAiqfomeBaseEnrichmentHandler,
  createAiqfomeCatalogHandler,
} from "../../supabase/functions/_shared/aiqfome-handlers";

const receiptId = "00000000-0000-4000-8000-000000000001";
const runId = "00000000-0000-4000-8000-000000000002";
const base = {
  base_key: "existing-base",
  record_ref: "opaque_42",
  base_revision: "revision-1",
  city_source_key: "paranavai-pr",
  source_store_id: "42",
  source_url: "https://aiqfome.com/PR/paranavai/test-store",
};
const observation = {
  city: {
    source_key: "paranavai-pr",
    display_name: "Paranavaí / PR",
    source_url: "https://aiqfome.com/restaurantes/paranavai-PR",
  },
  source_store_id: "42",
  display_name: "Loja sintética",
  source_url: base.source_url,
  source_status: "CLOSED",
  observed_at: "2026-09-07T05:30:00Z",
  html_sha256: "a".repeat(64),
};
const batch = {
  operation: "ingest_observations",
  receipt_id: receiptId,
  cycle_date: "2026-09-07",
  observations: [observation],
};
const env = {
  AIQFOME_BASE_ENRICHMENT_BASE_KEYS: '["existing-base"]',
  AIQFOME_BASE_ENRICHMENT_ENABLED: "true",
  AIQFOME_BASE_ENRICHMENT_ACK: "ADDITIVE_BASE_CONFIRMED",
  AIQFOME_BASE_ENRICHMENT_SECRET: "synthetic-test-secret-at-least-32-bytes",
  AIQFOME_CATALOG_SYNC_ENABLED: "true",
  AIQFOME_CATALOG_SYNC_ACK: "CLINIC_FINALIZED",
  AIQFOME_CATALOG_SYNC_SECRET: "synthetic-test-secret-at-least-32-bytes",
};
function request(body: unknown = base, headers: Record<string, string> = {}, method = "POST") {
  return new Request("http://local.invalid/ingress", {
    method,
    headers: {
      "content-type": "application/json",
      "x-eva-internal-secret": "synthetic-test-secret-at-least-32-bytes",
      ...headers,
    },
    ...(method === "GET" || method === "OPTIONS" ? {} : { body: JSON.stringify(body) }),
  });
}
function setup(kind: "base" | "catalog" = "base", override = {}) {
  const data =
    kind === "base"
      ? {
          outcome: "APPEND_ENRICHMENT_VERSION",
          reference_id: runId,
          appended: 1,
          has_more: false,
          next_cursor: null,
        }
      : { accepted: true, receipt_id: receiptId, appended: 1, run_id: runId };
  const rpc = vi.fn(async () => ({ data: data as unknown, error: null as unknown }));
  const config: Record<string, string | undefined> = { ...env, ...override };
  const handle = (
    kind === "base" ? createAiqfomeBaseEnrichmentHandler : createAiqfomeCatalogHandler
  )({ env: (name) => config[name], rpc });
  return { handle, rpc };
}

describe("private Aiqfome handlers", () => {
  it.each(["base", "catalog"] as const)("rejects weak %s secret configuration", async (kind) => {
    const prefix = kind === "base" ? "AIQFOME_BASE_ENRICHMENT" : "AIQFOME_CATALOG_SYNC";
    const { handle, rpc } = setup(kind, { [`${prefix}_SECRET`]: "a" });
    expect(
      (await handle(request(kind === "base" ? base : batch, { "x-eva-internal-secret": "a" })))
        .status,
    ).toBe(423);
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each([undefined, "not-json", "[]", "[null]"])(
    "requires valid base scope configuration %s",
    async (value) => {
      const { handle, rpc } = setup("base", { AIQFOME_BASE_ENRICHMENT_BASE_KEYS: value });
      expect((await handle(request())).status).toBe(423);
      expect(rpc).not.toHaveBeenCalled();
    },
  );
  it("rejects an otherwise valid reference outside authorized bases", async () => {
    const { handle, rpc } = setup();
    expect((await handle(request({ ...base, base_key: "another-existing-base" }))).status).toBe(
      403,
    );
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each(["base", "catalog"] as const)(
    "authenticates %s with actual SHA256 and sends exactly one scoped RPC",
    async (kind) => {
      const { handle, rpc } = setup(kind);
      const response = await handle(request(kind === "base" ? base : batch));
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({ external_effects: false });
      expect(rpc).toHaveBeenCalledTimes(1);
      expect(rpc).toHaveBeenCalledWith(
        kind === "base" ? "eva_aiqfome_base_enrichment_write" : "eva_aiqfome_catalog_write",
        {
          p_operation: kind === "base" ? "upsert_base_reference" : "ingest_observations",
          p_payload:
            kind === "base"
              ? base
              : {
                  receipt_id: receiptId,
                  cycle_date: batch.cycle_date,
                  observations: batch.observations,
                },
        },
      );
      expect([...response.headers.keys()].some((key) => key.startsWith("access-control"))).toBe(
        false,
      );
      expect(response.headers.get("cache-control")).toBe("no-store");
    },
  );
  it.each(["base", "catalog"] as const)(
    "rejects all %s gates before reading or RPC",
    async (kind) => {
      const prefix = kind === "base" ? "AIQFOME_BASE_ENRICHMENT" : "AIQFOME_CATALOG_SYNC";
      for (const [override, status] of [
        [{ [`${prefix}_ENABLED`]: undefined }, 423],
        [{ [`${prefix}_ENABLED`]: "false" }, 423],
        [{ [`${prefix}_ACK`]: "wrong" }, 423],
        [{ [`${prefix}_SECRET`]: undefined }, 401],
      ] as const) {
        const { handle, rpc } = setup(kind, override);
        const req = request(kind === "base" ? base : batch);
        expect((await handle(req)).status).toBe(status);
        expect(req.bodyUsed).toBe(false);
        expect(rpc).not.toHaveBeenCalled();
      }
    },
  );
  it.each(["", "synthetic-test-secret-at-least-32-bytex", "short", "a".repeat(4097)])(
    "rejects wrong secret %s without reading body",
    async (secret) => {
      const { handle, rpc } = setup();
      const req = request(base, { "x-eva-internal-secret": secret });
      expect((await handle(req)).status).toBe(401);
      expect(req.bodyUsed).toBe(false);
      expect(rpc).not.toHaveBeenCalled();
    },
  );
  it.each(["https://crm.yattatecnologia.com", "http://localhost:3000", "null", ""])(
    "denies Origin %s and emits no CORS",
    async (origin) => {
      const { handle, rpc } = setup();
      const response = await handle(request(base, { origin }));
      expect(response.status).toBe(403);
      expect(response.headers.has("access-control-allow-origin")).toBe(false);
      expect(rpc).not.toHaveBeenCalled();
    },
  );
  it.each(["GET", "OPTIONS"])("denies method %s", async (method) => {
    const { handle, rpc } = setup();
    expect((await handle(request(base, {}, method))).status).toBe(405);
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each([
    null,
    [],
    {},
    { ...base, base_key: "  " },
    { ...base, record_ref: " " },
    { ...base, base_revision: " " },
    { ...base, crm_lead_id: "unexpected" },
    { ...base, provenance: [] },
    { ...base, limit: 101 },
    { ...base, cursor: {} },
  ])("rejects malformed base payload %#", async (payload) => {
    const { handle, rpc } = setup();
    expect((await handle(request(payload))).status).toBe(400);
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each([
    "https://aiqfome.com/cidades",
    "https://aiqfome.com/PR/outra/test-store",
    "https://evil.invalid/PR/paranavai/test-store",
    `${base.source_url}#fragment`,
    `${base.source_url}?q=x`,
    `${base.source_url}/`,
    "https://aiqfome.com:443/PR/paranavai/test-store",
    "https://aiqfome.com/PR/paranavai/../paranavai/test-store",
    "https://aiqfome.com/XX/paranavai/test-store",
  ])("rejects noncanonical identity %s before RPC", async (source_url) => {
    const { handle, rpc } = setup();
    expect((await handle(request({ ...base, source_url }))).status).toBe(422);
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each(["0", "-1", "abc", "01"])("rejects store id %s", async (source_store_id) => {
    const { handle, rpc } = setup();
    expect((await handle(request({ ...base, source_store_id }))).status).toBe(422);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("preserves bounded historical cursor and provenance", async () => {
    const { handle, rpc } = setup();
    const payload = {
      ...base,
      limit: 20,
      cursor: { observed_at: observation.observed_at, id: runId },
      provenance: { evidence: "synthetic" },
    };
    expect((await handle(request(payload))).status).toBe(200);
    expect(rpc).toHaveBeenCalledWith(
      expect.any(String),
      expect.objectContaining({ p_payload: payload }),
    );
  });
  it.each([
    {},
    [],
    null,
    { outcome: "APPEND_ENRICHMENT_VERSION" },
    { outcome: "NO_MATCH", reason: "invented" },
  ])("fails closed on bad RPC shape %#", async (data) => {
    const { handle, rpc } = setup();
    rpc.mockResolvedValueOnce({ data, error: null });
    expect((await handle(request())).status).toBe(503);
  });
  it("returns domain review outcome and redacts internal exceptions", async () => {
    const { handle, rpc } = setup();
    rpc.mockResolvedValueOnce({
      data: {
        outcome: "REVIEW_REQUIRED",
        reason: "source_identity_conflict",
        secret: "must-not-leak",
      },
      error: null,
    });
    expect(await (await handle(request())).json()).toEqual({
      outcome: "REVIEW_REQUIRED",
      reason: "source_identity_conflict",
      external_effects: false,
    });
    rpc.mockRejectedValueOnce(new Error("private-secret-and-schema"));
    const response = await handle(request());
    expect(response.status).toBe(503);
    expect(await response.text()).not.toContain("private-secret");
  });
  it("preserves revision/provenance conflicts as a review outcome", async () => {
    const { handle, rpc } = setup();
    rpc.mockResolvedValueOnce({
      data: { outcome: "REVIEW_REQUIRED", reason: "revision_provenance_conflict" },
      error: null,
    });
    const response = await handle(request());
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      outcome: "REVIEW_REQUIRED",
      reason: "revision_provenance_conflict",
    });
  });
  it.each(["text/plain", "application/jsonx"])("requires JSON media type %s", async (type) => {
    const { handle, rpc } = setup();
    expect((await handle(request(base, { "content-type": type }))).status).toBe(415);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("rejects malformed JSON and invalid UTF8", async () => {
    const { handle, rpc } = setup();
    for (const body of ["{invalid", new Uint8Array([0xff])]) {
      const req = new Request("http://local.invalid", {
        method: "POST",
        headers: request().headers,
        body,
      });
      expect((await handle(req)).status).toBe(400);
    }
    expect(rpc).not.toHaveBeenCalled();
  });
  it("rejects advertised oversized input without consuming it", async () => {
    const { handle, rpc } = setup();
    const req = request(base, { "content-length": String(AIQFOME_MAX_REQUEST_BYTES + 1) });
    expect((await handle(req)).status).toBe(413);
    expect(req.bodyUsed).toBe(false);
    expect(rpc).not.toHaveBeenCalled();
  });
  it.each([undefined, "1"])(
    "cancels oversized UTF8 stream when declared size is %s",
    async (length) => {
      const { handle, rpc } = setup();
      let cancelled = false;
      const body = new ReadableStream<Uint8Array>({
        pull(controller) {
          controller.enqueue(new TextEncoder().encode("é".repeat(150_000)));
        },
        cancel() {
          cancelled = true;
        },
      });
      const headers = request().headers;
      if (length) headers.set("content-length", length);
      const req = new Request("http://local.invalid", {
        method: "POST",
        headers,
        body,
        duplex: "half",
      } as RequestInit);
      expect((await handle(req)).status).toBe(413);
      expect(cancelled).toBe(true);
      expect(rpc).not.toHaveBeenCalled();
    },
  );
  it.each([
    { ...batch, operation: "open_run" },
    { ...batch, observations: [] },
    { ...batch, observations: Array(21).fill(observation) },
    { ...batch, cycle_date: "2026-02-30" },
    { ...batch, receipt_id: "no-uuid" },
    { ...batch, extra: true },
    { ...batch, observations: [{ ...observation, observed_at: "2026-02-30T00:00:00Z" }] },
    { ...batch, observations: [{ ...observation, html_sha256: "not-a-hash" }] },
    { ...batch, observations: [{ ...observation, source_status: "OPENED" }] },
    {
      ...batch,
      observations: [
        { ...observation, city: { ...observation.city, source_url: "https://evil.invalid" } },
      ],
    },
  ])("rejects bad catalog envelope %# without RPC", async (payload) => {
    const { handle, rpc } = setup("catalog");
    expect((await handle(request(payload))).status).toBe(400);
    expect(rpc).not.toHaveBeenCalled();
  });
  it("rejects unrelated or unacknowledged catalog receipts", async () => {
    const { handle, rpc } = setup("catalog");
    rpc.mockResolvedValueOnce({
      data: { accepted: true, receipt_id: runId, appended: 1, run_id: runId },
      error: null,
    });
    expect((await handle(request(batch))).status).toBe(503);
    rpc.mockResolvedValueOnce({
      data: { accepted: false, receipt_id: receiptId, appended: 1, run_id: runId },
      error: null,
    });
    expect((await handle(request(batch))).status).toBe(503);
  });
  it.each([
    { ...observation, source_status: ["OPEN"] },
    { ...observation, city: { ...observation.city, source_url: [observation.city.source_url] } },
    { ...observation, city: { ...observation.city, display_name: "x".repeat(181) } },
    { ...observation, observed_at: "2026-09-07T24:00:00Z" },
  ])("rejects coerced fields and overflow values %#", async (item) => {
    const { handle, rpc } = setup("catalog");
    expect((await handle(request({ ...batch, observations: [item] }))).status).toBe(400);
    expect(rpc).not.toHaveBeenCalled();
  });
});

describe("Aiqfome store contacts", () => {
  const contacts = {
    phones: [
      { raw: "(44) 3000-0001", e164: "554430000001", kind: "LANDLINE" },
      { raw: "(44) 9-9999-0002", e164: "5544999990002", kind: "MOBILE" },
    ],
    activity: "água e gás",
    address: { street: "AVENIDA X", number: "1", neighborhood: "Centro", postal_code: "87025-000" },
  };
  const withContacts = (value: unknown) => ({
    ...batch,
    observations: [{ ...observation, contacts: value }],
  });
  function twoStep(second: unknown = { accepted: true, upserted: 1 }) {
    const rpc = vi.fn(async (name: string) => ({
      data:
        name === "eva_aiqfome_catalog_contacts_write"
          ? second
          : { accepted: true, receipt_id: receiptId, appended: 1, run_id: runId },
      error: null as unknown,
    }));
    const handle = createAiqfomeCatalogHandler({
      env: (name) => env[name as keyof typeof env],
      rpc,
    });
    return { handle, rpc };
  }
  it("strips contacts from the status ledger call and writes them with their own RPC", async () => {
    const { handle, rpc } = twoStep();
    const response = await handle(request(withContacts(contacts)));
    expect(response.status).toBe(200);
    expect(rpc).toHaveBeenCalledTimes(2);
    expect(rpc).toHaveBeenNthCalledWith(1, "eva_aiqfome_catalog_write", {
      p_operation: "ingest_observations",
      p_payload: {
        receipt_id: receiptId,
        cycle_date: batch.cycle_date,
        observations: [observation],
      },
    });
    expect(rpc).toHaveBeenNthCalledWith(2, "eva_aiqfome_catalog_contacts_write", {
      p_payload: {
        items: [
          {
            source_url: observation.source_url,
            source_store_id: observation.source_store_id,
            observed_at: observation.observed_at,
            contacts,
          },
        ],
      },
    });
  });
  it("does not acknowledge when the contacts RPC fails, so the worker replays the same payload", async () => {
    const { handle } = twoStep({ accepted: false });
    expect((await handle(request(withContacts(contacts)))).status).toBe(503);
  });
  it.each([
    { ...contacts, extra: 1 },
    { ...contacts, phones: [{ raw: "x", e164: "123", kind: "MOBILE" }] },
    { ...contacts, phones: [{ raw: "x", e164: "5544999990002", kind: "WHATSAPP" }] },
    { ...contacts, phones: Array(6).fill(contacts.phones[0]) },
    { ...contacts, address: { street: "x", cnpj: "1" } },
    "not-an-object",
  ])("rejects malformed contacts before any RPC", async (value) => {
    const { handle, rpc } = twoStep();
    expect((await handle(request(withContacts(value)))).status).toBe(400);
    expect(rpc).not.toHaveBeenCalled();
  });
});
