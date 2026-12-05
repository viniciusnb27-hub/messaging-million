import { createHash } from "node:crypto";

export type RfbRecord = { cnpj: string; [key: string]: unknown };
export type ChangeKind = "new" | "changed" | "unchanged" | "missing";
export type Change = {
  kind: ChangeKind;
  key: string;
  previous?: RfbRecord;
  current?: RfbRecord;
  hash?: string;
};

export type ManifestEntry = {
  name: string;
  size: number;
  sha256?: string;
  etag?: string;
  lastModified?: string;
};
export type ManifestDecision = "download" | "unchanged" | "changed";

/** Normalizes CNPJ as text, preserving alphanumeric CNPJ (2026+ format). */
export function normalizeCnpj(value: unknown): string {
  const normalized = String(value ?? "")
    .trim()
    .toUpperCase()
    .replace(/[^0-9A-Z]/g, "");
  // Receita: 12 alphanumeric base positions plus two numeric check digits.
  if (!/^[0-9A-Z]{12}[0-9]{2}$/.test(normalized)) {
    throw new Error("invalid_cnpj_format");
  }
  return normalized;
}

function canonical(value: unknown): string {
  if (value === undefined) return "null";
  if (value === null || typeof value !== "object") return JSON.stringify(value);
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  const object = value as Record<string, unknown>;
  const keys = Object.keys(object)
    .filter((key) => object[key] !== undefined)
    .sort();
  return `{${keys.map((key) => `${JSON.stringify(key)}:${canonical(object[key])}`).join(",")}}`;
}

export function canonicalRecord(record: RfbRecord): string {
  const normalized = { ...record, cnpj: normalizeCnpj(record.cnpj) };
  return canonical(normalized);
}

export function recordHash(record: RfbRecord): string {
  return createHash("sha256").update(canonicalRecord(record), "utf8").digest("hex");
}

export function decideManifest(current: ManifestEntry, previous?: ManifestEntry): ManifestDecision {
  if (!previous) return "download";
  if (current.sha256 && previous.sha256) {
    return current.sha256.toLowerCase() === previous.sha256.toLowerCase() ? "unchanged" : "changed";
  }
  const hasComparableMetadata = Boolean(
    current.etag || previous.etag || current.lastModified || previous.lastModified,
  );
  return hasComparableMetadata &&
    current.size === previous.size &&
    current.etag === previous.etag &&
    current.lastModified === previous.lastModified
    ? "unchanged"
    : "changed";
}

export type DiffOptions = { maxChangeRatio?: number; minRecords?: number };
export type DiffResult = {
  changes: Change[];
  counts: Record<ChangeKind, number>;
  accepted: boolean;
  reason?: string;
};

function indexedRecords(records: Iterable<RfbRecord>, label: string): Map<string, RfbRecord> {
  const indexed = new Map<string, RfbRecord>();
  for (const record of records) {
    const key = normalizeCnpj(record.cnpj);
    if (indexed.has(key)) throw new Error(`duplicate_cnpj:${label}:${key}`);
    indexed.set(key, { ...record, cnpj: key });
  }
  return indexed;
}

/** Computes a fail-closed diff. Missing records are reported, never deleted. */
export function diffRecords(
  previous: Iterable<RfbRecord>,
  current: Iterable<RfbRecord>,
  options: DiffOptions = {},
): DiffResult {
  const oldMap = indexedRecords(previous, "previous");
  const newMap = indexedRecords(current, "current");
  const changes: Change[] = [];
  for (const [key, record] of newMap) {
    const old = oldMap.get(key);
    if (!old) changes.push({ kind: "new", key, current: record, hash: recordHash(record) });
    else if (recordHash(old) !== recordHash(record))
      changes.push({
        kind: "changed",
        key,
        previous: old,
        current: record,
        hash: recordHash(record),
      });
    else changes.push({ kind: "unchanged", key, current: record, hash: recordHash(record) });
  }
  for (const [key, record] of oldMap)
    if (!newMap.has(key)) changes.push({ kind: "missing", key, previous: record });
  const counts = { new: 0, changed: 0, unchanged: 0, missing: 0 } as Record<ChangeKind, number>;
  for (const change of changes) counts[change.kind]++;
  const baseline = Math.max(oldMap.size, newMap.size, 1);
  const ratio = oldMap.size ? (counts.new + counts.changed + counts.missing) / baseline : 0;
  const max = options.maxChangeRatio ?? 0.5;
  const min = options.minRecords ?? 0;
  const accepted = newMap.size >= min && ratio <= max;
  return {
    changes,
    counts,
    accepted,
    reason: accepted ? undefined : `volume anomaly: ratio=${ratio}, records=${newMap.size}`,
  };
}

export type ReleaseState = "running" | "completed" | "failed";

export class ReleaseLedger {
  private readonly states = new Map<string, ReleaseState>();

  state(releaseId: string): ReleaseState | undefined {
    return this.states.get(releaseId);
  }

  begin(releaseId: string): boolean {
    const state = this.state(releaseId);
    if (state === "running" || state === "completed") return false;
    this.states.set(releaseId, "running");
    return true;
  }

  complete(releaseId: string): void {
    if (this.state(releaseId) !== "running") throw new Error("release_not_running");
    this.states.set(releaseId, "completed");
  }

  fail(releaseId: string): void {
    if (this.state(releaseId) !== "running") throw new Error("release_not_running");
    this.states.set(releaseId, "failed");
  }
}
