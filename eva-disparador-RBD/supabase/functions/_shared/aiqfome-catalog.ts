export type AiqfomeStoreStatus = "OPEN" | "CLOSED" | "UNKNOWN";

export type AiqfomeCity = {
  sourceKey: string;
  displayName: string;
  sourceUrl: string;
};

export type AiqfomeStoreSnapshot = {
  sourceStoreId: string;
  displayName: string;
  sourceUrl: string;
  sourceStatus: AiqfomeStoreStatus;
  observedAt: string;
  city: AiqfomeCity;
  rawStatus: string | null;
};

/**
 * The only base projection accepted by the Aiqfome enrichment adapter.
 *
 * It deliberately contains no mutable commercial fields (owner, stage,
 * contact details, notes, etc.). A caller must establish this source link in
 * a separate, reviewed operation before a public observation can be attached
 * to an existing lead. Display-name or city-only matches are never enough.
 */
export type AiqfomeLeadBaseRecord = {
  leadId: string;
  baseRevision: string;
  aiqfomeLink?: {
    sourceStoreId: string;
    citySourceKey: string;
    sourceUrl: string;
  };
};

export type AiqfomeEnrichmentVersion = {
  kind: "aiqfome_store_observation_v1";
  versionKey: string;
  source: {
    provider: "AIQFOME";
    sourceStoreId: string;
    citySourceKey: string;
    sourceUrl: string;
    observedAt: string;
  };
  attributes: {
    displayName: string;
    sourceStatus: AiqfomeStoreStatus;
    rawStatus: string | null;
  };
  externalEffects: false;
};

export type AiqfomeLeadReconciliation =
  | {
      outcome: "APPEND_ENRICHMENT_VERSION";
      leadId: string;
      baseRevision: string;
      enrichment: AiqfomeEnrichmentVersion;
    }
  | {
      outcome: "NO_MATCH";
      reason: "source_link_missing";
    }
  | {
      outcome: "REVIEW_REQUIRED";
      reason:
        | "multiple_authoritative_links"
        | "source_url_changed"
        | "source_identity_conflict"
        | "malformed_base_link";
      leadIds: string[];
    }
  | {
      outcome: "REJECTED";
      reason: "invalid_snapshot";
    };

const compact = (value: unknown, maxLength = 280) => {
  if (typeof value !== "string" && typeof value !== "number") return "";
  return String(value).replace(/\s+/g, " ").trim().slice(0, maxLength);
};

function safeUrl(value: unknown, baseUrl: string): string | null {
  try {
    const url = new URL(String(value), baseUrl);
    if (
      url.protocol !== "https:" ||
      url.hostname !== "aiqfome.com" ||
      url.port ||
      url.username ||
      url.password
    )
      return null;
    url.hash = "";
    return url.toString();
  } catch {
    return null;
  }
}

function validLeadReference(value: unknown) {
  return typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9:_-]{0,179}$/.test(value);
}

function validBaseRevision(value: unknown) {
  return typeof value === "string" && value.trim().length > 0 && value.trim().length <= 180;
}

function validCitySourceKey(value: unknown) {
  return typeof value === "string" && /^[a-z0-9][a-z0-9-]{0,119}$/.test(value);
}

function validSourceStoreId(value: unknown) {
  return typeof value === "string" && /^[1-9][0-9]{0,119}$/.test(value);
}

type AiqfomeStoreUrl = {
  sourceUrl: string;
  stateCode: string;
  citySlug: string;
  storeSlug: string;
};

export function parseAiqfomeStoreUrl(value: unknown): AiqfomeStoreUrl | null {
  if (typeof value !== "string" || value.length > 2048) return null;
  const match =
    /^https:\/\/aiqfome\.com\/([A-Z]{2})\/([a-z0-9]+(?:-[a-z0-9]+)*)\/([a-z0-9]+(?:-[a-z0-9]+)*)$/.exec(
      value,
    );
  if (!match) return null;
  if (
    !new Set([
      "AC",
      "AL",
      "AP",
      "AM",
      "BA",
      "CE",
      "DF",
      "ES",
      "GO",
      "MA",
      "MT",
      "MS",
      "MG",
      "PA",
      "PB",
      "PR",
      "PE",
      "PI",
      "RJ",
      "RN",
      "RS",
      "RO",
      "RR",
      "SC",
      "SP",
      "SE",
      "TO",
    ]).has(match[1])
  )
    return null;
  return { sourceUrl: value, stateCode: match[1], citySlug: match[2], storeSlug: match[3] };
}

export function aiqfomeCityMatchesSource(source: AiqfomeStoreUrl, citySourceKey: unknown) {
  return (
    citySourceKey === source.citySlug ||
    citySourceKey === `${source.citySlug}-${source.stateCode.toLowerCase()}`
  );
}

function readJsonValue(source: string, offset: number): unknown | null {
  const start = source.slice(offset).search(/[[{]/);
  if (start < 0) return null;
  const index = offset + start;
  const open = source[index];
  const close = open === "{" ? "}" : "]";
  let depth = 0;
  let quote = "";
  let escaped = false;
  for (let cursor = index; cursor < source.length; cursor += 1) {
    const char = source[cursor];
    if (quote) {
      if (escaped) escaped = false;
      else if (char === "\\") escaped = true;
      else if (char === quote) quote = "";
      continue;
    }
    if (char === '"' || char === "'") {
      quote = char;
      continue;
    }
    if (char === open) depth += 1;
    if (char === close) depth -= 1;
    if (depth === 0) {
      try {
        return JSON.parse(source.slice(index, cursor + 1));
      } catch {
        return null;
      }
    }
  }
  return null;
}

function assignedJson(html: string, name: string): unknown | null {
  const escapedName = name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const match = new RegExp(
    `(?:^|[;\\n>])\\s*(?:(?:const|let|var)\\s+)?(?:window\\.)?${escapedName}\\s*=`,
    "i",
  ).exec(html);
  return match ? readJsonValue(html, match.index + match[0].length) : null;
}

function slug(value: string) {
  return value
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

function normalizeStatus(value: unknown): AiqfomeStoreStatus {
  const normalized = compact(value)
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase();
  if (/^(?:fechado|fechada|closed|indisponivel)$/.test(normalized)) return "CLOSED";
  if (/^(?:aberto|aberta|open|disponivel)$/.test(normalized)) return "OPEN";
  return "UNKNOWN";
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

/** Parses the public cities directory only. It accepts explicit JSON payloads
 * and anchor links, but does not infer cities from arbitrary page text. */
export function parseAiqfomeCityDirectory(
  html: string,
  directoryUrl = "https://aiqfome.com/cidades",
) {
  const result = new Map<string, AiqfomeCity>();
  const payload = assignedJson(html, "cidades");
  if (Array.isArray(payload)) {
    for (const item of payload) {
      const row = asRecord(item);
      if (!row) continue;
      const displayName = compact(row.nome ?? row.name ?? row.cidade);
      const sourceUrl = safeUrl(row.url ?? row.link ?? row.href, directoryUrl);
      const sourceKey = slug(compact(row.slug ?? row.id, 120)) || slug(displayName);
      if (displayName && sourceUrl && sourceKey)
        result.set(sourceUrl, { sourceKey, displayName, sourceUrl });
    }
  }
  for (const match of html.matchAll(/<a\b[^>]*href=["']([^"']+)["'][^>]*>([\s\S]*?)<\/a>/gi)) {
    const sourceUrl = safeUrl(match[1], directoryUrl);
    const displayName = compact(match[2].replace(/<[^>]+>/g, ""));
    if (
      !sourceUrl ||
      !displayName ||
      !/^\/cidade\/[a-z0-9-]+\/?$/.test(new URL(sourceUrl).pathname)
    )
      continue;
    const sourceKey = slug(displayName).slice(0, 120);
    if (sourceKey && !result.has(sourceUrl))
      result.set(sourceUrl, { sourceKey, displayName, sourceUrl });
  }
  return [...result.values()].sort((left, right) => left.sourceKey.localeCompare(right.sourceKey));
}

/** Extracts a store snapshot from the structured public payload rendered by a
 * store page. A missing or altered source payload is rejected rather than
 * guessed, so later source changes cannot silently corrupt the catalog. */
export function parseAiqfomeStoreSnapshot(input: {
  html: string;
  city: AiqfomeCity;
  sourceUrl: string;
  observedAt: string;
}): AiqfomeStoreSnapshot | null {
  if (!Number.isFinite(Date.parse(input.observedAt))) return null;
  const row = asRecord(assignedJson(input.html, "restaurantenovo"));
  if (!row) return null;
  const rawId = row.id ?? row.restaurant_id ?? row.restaurantId;
  if (typeof rawId === "number" && !Number.isSafeInteger(rawId)) return null;
  const sourceStoreId = compact(row.id ?? row.restaurant_id ?? row.restaurantId);
  const displayName = compact(row.nome ?? row.name ?? row.nome_fantasia);
  const source = parseAiqfomeStoreUrl(input.sourceUrl);
  const storeSlug = compact(row.slug);
  const sourceCity = asRecord(row.cidade);
  const citySlug = compact(sourceCity?.slug);
  if (
    !source ||
    !validSourceStoreId(sourceStoreId) ||
    !/^[a-z0-9-]+$/.test(storeSlug) ||
    !/^[a-z0-9-]+$/.test(citySlug) ||
    source.storeSlug !== storeSlug ||
    source.citySlug !== citySlug ||
    !aiqfomeCityMatchesSource(source, input.city.sourceKey)
  )
    return null;
  if (!sourceStoreId || !displayName) return null;
  const rawStatus = compact(row.status ?? row.status_loja ?? row.store_status) || null;
  return {
    sourceStoreId,
    displayName,
    sourceUrl: source.sourceUrl,
    sourceStatus: normalizeStatus(rawStatus),
    observedAt: new Date(input.observedAt).toISOString(),
    city: input.city,
    rawStatus,
  };
}

/**
 * Produces an append-only enrichment instruction for an already linked base
 * record. This function does not mutate the base record and does not make
 * probabilistic matches: a full, previously reviewed Aiqfome source identity
 * is required. Callers must persist the returned version separately from the
 * lead and protect the base revision with optimistic concurrency.
 */
export function reconcileAiqfomeStoreSnapshot(
  snapshot: AiqfomeStoreSnapshot,
  baseRecords: readonly AiqfomeLeadBaseRecord[],
): AiqfomeLeadReconciliation {
  if (!snapshot || !snapshot.city) return { outcome: "REJECTED", reason: "invalid_snapshot" };
  const snapshotSource = parseAiqfomeStoreUrl(snapshot.sourceUrl);
  const snapshotUrl = snapshotSource?.sourceUrl ?? null;
  const expectedCityKeys = snapshotSource
    ? [
        snapshotSource.citySlug,
        `${snapshotSource.citySlug}-${snapshotSource.stateCode.toLowerCase()}`,
      ]
    : [];
  const observedAt = Number.isFinite(Date.parse(snapshot.observedAt))
    ? new Date(snapshot.observedAt).toISOString()
    : null;
  if (
    !snapshotUrl ||
    !snapshotSource ||
    !observedAt ||
    !validSourceStoreId(snapshot.sourceStoreId) ||
    !validCitySourceKey(snapshot.city.sourceKey) ||
    !expectedCityKeys.includes(snapshot.city.sourceKey) ||
    !compact(snapshot.displayName) ||
    !["OPEN", "CLOSED", "UNKNOWN"].includes(snapshot.sourceStatus)
  )
    return { outcome: "REJECTED", reason: "invalid_snapshot" };

  const sameStore = baseRecords.filter(
    (record) => record.aiqfomeLink?.sourceStoreId === snapshot.sourceStoreId,
  );
  const sameSource = sameStore.filter(
    (record) => record.aiqfomeLink?.citySourceKey === snapshot.city.sourceKey,
  );
  const exactIdentity = sameSource.filter((record) => {
    const linkUrl = parseAiqfomeStoreUrl(record.aiqfomeLink?.sourceUrl)?.sourceUrl;
    return linkUrl === snapshotUrl;
  });

  const relevantIds = [...new Set([...sameStore, ...sameSource].map((record) => record.leadId))]
    .filter(validLeadReference)
    .sort();
  if (
    sameStore.some(
      (record) => !validLeadReference(record.leadId) || !validBaseRevision(record.baseRevision),
    )
  )
    return { outcome: "REVIEW_REQUIRED", reason: "malformed_base_link", leadIds: relevantIds };
  if (sameSource.some((record) => !parseAiqfomeStoreUrl(record.aiqfomeLink?.sourceUrl)))
    return { outcome: "REVIEW_REQUIRED", reason: "malformed_base_link", leadIds: relevantIds };
  if (exactIdentity.length > 1)
    return {
      outcome: "REVIEW_REQUIRED",
      reason: "multiple_authoritative_links",
      leadIds: relevantIds,
    };
  if (exactIdentity.length === 1 && sameStore.length !== 1)
    return { outcome: "REVIEW_REQUIRED", reason: "source_identity_conflict", leadIds: relevantIds };
  if (exactIdentity.length === 1) {
    const record = exactIdentity[0];
    if (!validLeadReference(record.leadId) || !validBaseRevision(record.baseRevision))
      return { outcome: "REVIEW_REQUIRED", reason: "malformed_base_link", leadIds: relevantIds };
    return {
      outcome: "APPEND_ENRICHMENT_VERSION",
      leadId: record.leadId,
      baseRevision: record.baseRevision,
      enrichment: {
        kind: "aiqfome_store_observation_v1",
        versionKey: `aiqfome:${snapshot.city.sourceKey}:${snapshot.sourceStoreId}:${observedAt}`,
        source: {
          provider: "AIQFOME",
          sourceStoreId: snapshot.sourceStoreId,
          citySourceKey: snapshot.city.sourceKey,
          sourceUrl: snapshotUrl,
          observedAt,
        },
        attributes: {
          displayName: compact(snapshot.displayName),
          sourceStatus: snapshot.sourceStatus,
          rawStatus: compact(snapshot.rawStatus) || null,
        },
        externalEffects: false,
      },
    };
  }
  if (sameSource.length)
    return { outcome: "REVIEW_REQUIRED", reason: "source_url_changed", leadIds: relevantIds };
  if (sameStore.length)
    return { outcome: "REVIEW_REQUIRED", reason: "source_identity_conflict", leadIds: relevantIds };
  return { outcome: "NO_MATCH", reason: "source_link_missing" };
}

export function parseAiqfomeStoreUrlsFromCityPage(html: string, cityUrl: string) {
  const urls = new Set<string>();
  for (const match of html.matchAll(/<a\b[^>]*href=["']([^"']+)["']/gi)) {
    if (match[1].includes("#")) continue;
    const source = parseAiqfomeStoreUrl(safeUrl(match[1], cityUrl));
    if (source) urls.add(source.sourceUrl);
  }
  return [...urls].sort();
}

export function assertAiqfomeSyncEnabled(env: Record<string, string | undefined>) {
  if (env.AIQFOME_CATALOG_SYNC_ENABLED !== "true") throw new Error("aiqfome_catalog_sync_disabled");
  if (env.AIQFOME_CATALOG_SYNC_ACK !== "CLINIC_FINALIZED")
    throw new Error("aiqfome_catalog_clinic_gate_unacknowledged");
}
