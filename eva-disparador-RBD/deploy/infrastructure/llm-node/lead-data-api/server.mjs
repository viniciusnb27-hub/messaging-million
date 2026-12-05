import http from "node:http";
import crypto from "node:crypto";
import { createPgPool } from "./postgres-adapter.mjs";
import {
  BaseRequestError,
  IMPORT_BATCH_MAX,
  QUEUE_PAGE_MAX,
  createBaseStore,
} from "./base-leads.mjs";

const HOST = process.env.LEAD_DATA_API_HOST || "127.0.0.1";
const PORT = Number(process.env.LEAD_DATA_API_PORT || "8088");
const MODE = process.env.LEAD_DATA_API_MODE || "OFF";
const KEY_ID = process.env.LEAD_DATA_S2S_KEY_ID || "";
const SECRET = process.env.LEAD_DATA_S2S_SECRET || "";
const MAX_BODY = 120_000; // importação: até 200 linhas por lote
const REPLAY_WINDOW_MS = 60_000;
const MAX_NONCES = 10_000;
const seenNonces = new Map();
const BASE_OPERATIONS = new Set([
  "base.stats",
  "base.import",
  "base.offered",
  "base.regions",
  "base.config",
  "base.config_save",
  "base.segments",
  "base.segments_save",
]);
const ALLOWED = new Set([
  "overview",
  "segment.preview",
  "segment.exact",
  "sample",
  "contacts",
  ...BASE_OPERATIONS,
]);
const MAX_CONTACTS_PAGE = QUEUE_PAGE_MAX;
const ADAPTER_SCHEMA_VERSION = 1;

function send(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store, max-age=0",
    "content-length": Buffer.byteLength(payload),
  });
  res.end(payload);
}

function safeEqual(leftValue, rightValue) {
  const left = Buffer.from(leftValue || "");
  const right = Buffer.from(rightValue || "");
  return left.length === right.length && crypto.timingSafeEqual(left, right);
}

function cleanReplayCache(now) {
  for (const [nonce, observedAt] of seenNonces) {
    if (now - observedAt > REPLAY_WINDOW_MS) seenNonces.delete(nonce);
  }
}

function verifySignature(req, rawBody) {
  if (!KEY_ID || !SECRET || SECRET.length < 32) return false;
  const keyId = String(req.headers["x-eva-key-id"] || "");
  const timestamp = String(req.headers["x-eva-timestamp"] || "");
  const nonce = String(req.headers["x-eva-nonce"] || "");
  const signature = String(req.headers["x-eva-signature"] || "");
  if (!safeEqual(keyId, KEY_ID)) return false;
  if (!/^\d{13}$/.test(timestamp) || !/^[0-9a-f-]{36}$/i.test(nonce)) return false;
  if (!/^[0-9a-f]{64}$/i.test(signature)) return false;
  const now = Date.now();
  if (Math.abs(now - Number(timestamp)) > REPLAY_WINDOW_MS) return false;
  cleanReplayCache(now);
  if (seenNonces.size >= MAX_NONCES) return false;
  if (seenNonces.has(nonce)) return false;
  const expected = crypto
    .createHmac("sha256", SECRET)
    .update(`${timestamp}.${nonce}.${rawBody}`)
    .digest("hex");
  if (!safeEqual(expected, signature)) return false;
  seenNonces.set(nonce, now);
  return true;
}

async function readBody(req) {
  const length = Number(req.headers["content-length"] || "0");
  if (!Number.isFinite(length) || length > MAX_BODY) return null;
  const chunks = [];
  let bytes = 0;
  for await (const chunk of req) {
    bytes += chunk.length;
    if (bytes > MAX_BODY) return null;
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString("utf8");
}

function validatePayload(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  if (value.schemaVersion !== ADAPTER_SCHEMA_VERSION || value.externalEffects !== false)
    return null;
  if (!ALLOWED.has(value.operation)) return null;
  if (
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
      value.empresaId || "",
    ) ||
    value.tenantId !== value.empresaId
  )
    return null;
  const isContacts = value.operation === "contacts";
  const limit =
    value.limit == null
      ? null
      : Math.max(1, Math.min(Number(value.limit) || 1, isContacts ? MAX_CONTACTS_PAGE : 100));
  const cursor = value.cursor == null ? null : value.cursor;
  if (cursor !== null && (typeof cursor !== "string" || cursor.length > 200 || !isContacts))
    return null;
  const filters = value.filters ?? {};
  if (!filters || typeof filters !== "object" || Array.isArray(filters)) return null;
  const allowedFilterKeys = new Set([
    "source",
    "activeOnly",
    "mei",
    "ifood",
    "market",
    "cnae",
    "phone",
    "uf",
    "city",
    "contactState",
    "fit",
    "product",
    "by",
    "pilot",
    "personType",
  ]);
  const filterEntries = Object.entries(filters);
  if (
    filterEntries.length > allowedFilterKeys.size ||
    !filterEntries.every(
      ([key, item]) =>
        allowedFilterKeys.has(key) &&
        (typeof item === "boolean" || (typeof item === "string" && item.length <= 120)),
    )
  )
    return null;
  const out = {
    operation: value.operation,
    tenantId: value.tenantId,
    empresaId: value.empresaId,
    filters,
    limit,
    cursor,
  };
  if (value.operation === "base.import") {
    if (!Array.isArray(value.rows) || value.rows.length > IMPORT_BATCH_MAX) return null;
    out.rows = value.rows;
    out.lote = typeof value.lote === "string" ? value.lote.slice(0, 80) : "";
  }
  if (value.operation === "base.config_save") {
    if (!Array.isArray(value.rules) || value.rules.length > 200) return null;
    if (!Array.isArray(value.targets) || value.targets.length > 50) return null;
    out.rules = value.rules;
    out.targets = value.targets;
  }
  if (value.operation === "base.segments_save") {
    if (!Array.isArray(value.segments) || value.segments.length > 30) return null;
    if (!value.bonus || typeof value.bonus !== "object" || Array.isArray(value.bonus)) return null;
    out.segments = value.segments;
    out.bonus = value.bonus;
  }
  if (value.operation === "base.offered") {
    if (!Array.isArray(value.phones) || value.phones.length > QUEUE_PAGE_MAX) return null;
    out.phones = value.phones.map(String);
  }
  return out;
}

function fixtureData(operation) {
  const observedAt = new Date().toISOString();
  if (operation === "overview") {
    return {
      dataMode: "NODE_PRIMARY",
      sourceLabel: "Lead Data API fixture",
      freshness: "UNKNOWN",
      observedAt,
      metrics: [],
      geography: [],
      markets: [],
      ifood: [],
      quality: [],
    };
  }
  if (operation === "base.stats")
    return {
      groups: [],
      chips: [],
      job: { alive: false, lastBeatAt: null, ratePerMin: 0, waitingToCheck: 0 },
      observedAt,
      freshness: "UNKNOWN",
    };
  if (operation === "base.regions")
    return { product: "mobimedical", by: "ddd", rows: [], observedAt, freshness: "UNKNOWN" };
  if (operation === "base.config")
    return {
      product: "mobimedical",
      products: [],
      rules: [],
      targets: [],
      observedAt,
      freshness: "UNKNOWN",
    };
  if (operation === "base.config_save") return { saved: true, rules: 0, targets: 0 };
  if (operation === "base.segments")
    return {
      product: "mobimedical",
      segments: [],
      bonus: { maximum: 20, step: 3 },
      publicFunnelPrefixes: [],
      observedAt,
      freshness: "UNKNOWN",
    };
  if (operation === "base.segments_save") return { saved: true, segments: 0 };
  if (operation === "base.import") return { received: 0, inserted: 0, merged: 0, rejected: {} };
  if (operation === "base.offered") return { marked: 0 };
  if (operation === "sample") return [];
  if (operation === "contacts")
    return { rows: [], nextCursor: null, observedAt, freshness: "UNKNOWN" };
  return {
    universe: 0,
    contactable: 0,
    eligible: 0,
    suppressed: 0,
    duplicates: 0,
    stale: 0,
    estimated: operation === "segment.preview",
    observedAt,
    freshness: "UNKNOWN",
  };
}

let baseStorePromise = null;
/**
 * POSTGRES: a Base de Leads (esquema eva_base, usuário de escrita LEAD_BASE_DSN). A fila de
 * disparo (`contacts`) só devolve quem tem WhatsApp confirmado; o resto das operações de leitura
 * da Receita segue adapter_not_ready.
 */
function baseStore() {
  baseStorePromise ??= createPgPool(process.env.LEAD_BASE_DSN || "", { readOnly: false }).then(
    (pool) => createBaseStore({ pool }),
  );
  return baseStorePromise;
}

async function executeSemanticQuery(payload) {
  if (MODE === "FIXTURE") return fixtureData(payload.operation);
  const isBase = payload.operation === "contacts" || BASE_OPERATIONS.has(payload.operation);
  if (MODE === "POSTGRES" && isBase) {
    try {
      const store = await baseStore();
      if (payload.operation === "contacts") return await store.queue(payload);
      if (payload.operation === "base.stats") return await store.stats();
      if (payload.operation === "base.regions")
        return await store.regions({ product: payload.filters.product, by: payload.filters.by });
      if (payload.operation === "base.config")
        return await store.getConfig(payload.filters.product);
      if (payload.operation === "base.segments")
        return await store.getSegments(payload.filters.product);
      if (payload.operation === "base.segments_save")
        return await store.saveSegments({
          product: payload.filters.product,
          segments: payload.segments,
          bonus: payload.bonus,
        });
      if (payload.operation === "base.config_save")
        return await store.saveConfig({
          product: payload.filters.product,
          rules: payload.rules,
          targets: payload.targets,
        });
      if (payload.operation === "base.offered") return await store.markOffered(payload.phones);
      return await store.importRows(payload.rows, { lote: payload.lote });
    } catch (error) {
      if (error instanceof BaseRequestError)
        throw Object.assign(new Error(error.code), { code: error.code });
      baseStorePromise = null; // recria o pool na próxima chamada; nada vai para o log
      throw Object.assign(new Error("lead_data_unavailable"), { code: "lead_data_unavailable" });
    }
  }
  throw Object.assign(new Error("LEAD_DATA_POSTGRES_ADAPTER_NOT_READY"), {
    code: "adapter_not_ready",
  });
}

const server = http.createServer(async (req, res) => {
  if (req.method === "GET" && req.url === "/healthz") {
    return send(res, MODE === "OFF" ? 503 : 200, {
      status: MODE === "OFF" ? "disabled" : "ok",
      mode: MODE,
      externalEffects: false,
    });
  }
  if (req.method !== "POST" || req.url !== "/api/v1/query")
    return send(res, 404, { error: "not_found" });
  if (MODE === "OFF") return send(res, 503, { error: "lead_data_api_disabled" });
  const rawBody = await readBody(req);
  if (rawBody == null) return send(res, 413, { error: "payload_too_large" });
  if (!verifySignature(req, rawBody)) return send(res, 401, { error: "unauthorized" });
  let parsed;
  try {
    parsed = JSON.parse(rawBody);
  } catch {
    return send(res, 400, { error: "invalid_json" });
  }
  const payload = validatePayload(parsed);
  if (!payload) return send(res, 400, { error: "invalid_request" });
  try {
    return send(res, 200, { data: await executeSemanticQuery(payload), externalEffects: false });
  } catch (error) {
    return send(
      res,
      error?.code === "lead_data_unavailable" || error?.code === "adapter_not_ready" ? 503 : 400,
      {
        error: error?.code || "lead_data_unavailable",
        externalEffects: false,
      },
    );
  }
});

server.requestTimeout = 10_000;
server.headersTimeout = 5_000;
server.keepAliveTimeout = 5_000;
server.maxRequestsPerSocket = 100;

server.listen(PORT, HOST, () => {
  console.log(
    JSON.stringify({ event: "lead_data_api_started", host: HOST, port: PORT, mode: MODE }),
  );
});
