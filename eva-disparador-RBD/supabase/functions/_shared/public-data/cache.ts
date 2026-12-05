export interface CacheEntry {
  value: unknown;
  storedAt: number;
  freshUntil: number;
  evidenceId?: string;
}
export type CacheState = "MISS" | "FRESH" | "STALE_ALLOWED" | "STALE_FORBIDDEN";
export type FreshnessRequirement = "fresh" | "allow_stale" | "live" | undefined;

export function cacheUsableForRequirement(
  state: CacheState,
  requirement: FreshnessRequirement,
): boolean {
  if (state === "FRESH") return true;
  return state === "STALE_ALLOWED" && requirement !== "fresh" && requirement !== "live";
}

export function cacheState(
  entry: CacheEntry | null,
  now = Date.now(),
  staleAllowed = false,
): CacheState {
  if (!entry) return "MISS" as const;
  if (now <= entry.freshUntil) return "FRESH" as const;
  return staleAllowed ? ("STALE_ALLOWED" as const) : ("STALE_FORBIDDEN" as const);
}

export class CircuitBreaker {
  private failures = 0;
  private openedAt = 0;
  constructor(
    private readonly threshold = 3,
    private readonly cooldownMs = 30_000,
  ) {}
  isOpen(now = Date.now()) {
    return this.failures >= this.threshold && now - this.openedAt < this.cooldownMs;
  }
  success() {
    this.failures = 0;
    this.openedAt = 0;
  }
  failure(now = Date.now()) {
    this.failures += 1;
    if (this.failures >= this.threshold) this.openedAt = now;
  }
}

export function isTransient(status: number) {
  return status === 408 || status === 425 || status === 429 || status >= 500;
}

export function cacheAgeSeconds(entry: CacheEntry | null, now = Date.now()) {
  return entry ? Math.max(0, Math.floor((now - entry.storedAt) / 1000)) : null;
}

export function retryDelayMs(attempt: number, random = Math.random()) {
  const exponential = Math.min(2_000, 250 * 2 ** attempt);
  return exponential + Math.floor(Math.max(0, Math.min(0.999, random)) * 100);
}
