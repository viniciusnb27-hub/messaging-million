import { describe, expect, it } from "vitest";
import {
  createInternalSecretCache,
  INTERNAL_SECRET_CACHE_TTL_MS,
} from "../../supabase/functions/_shared/request-security-core";
import {
  blastCronTriggerTimeoutMs,
  BLAST_CRON_TRIGGER_TIMEOUT_MS,
} from "../../supabase/functions/_shared/blastBatch";

describe("cache do segredo interno", () => {
  const secret = "s".repeat(40);

  it("só vale depois de lembrar e expira em 60 s", () => {
    let now = 1_000;
    const cache = createInternalSecretCache(INTERNAL_SECRET_CACHE_TTL_MS, () => now);
    expect(cache.isValid(secret)).toBe(false);
    cache.remember(secret);
    now += 59_999;
    expect(cache.isValid(secret)).toBe(true);
    now += 1;
    expect(cache.isValid(secret)).toBe(false);
  });

  it("não confunde segredos diferentes e limita o tamanho", () => {
    const cache = createInternalSecretCache(60_000, () => 0);
    cache.remember(secret);
    expect(cache.isValid(`${secret}x`)).toBe(false);
    for (let i = 0; i < 40; i += 1) cache.remember(`${i}`.padEnd(40, "k"));
    expect(cache.isValid(secret)).toBe(false);
    expect(cache.isValid("39".padEnd(40, "k"))).toBe(true);
  });

  it("clear esquece tudo", () => {
    const cache = createInternalSecretCache(60_000, () => 0);
    cache.remember(secret);
    cache.clear();
    expect(cache.isValid(secret)).toBe(false);
  });
});

describe("orçamento do blast-cron", () => {
  it("dá o teto por disparo no início", () => {
    expect(blastCronTriggerTimeoutMs(0, 0)).toBe(BLAST_CRON_TRIGGER_TIMEOUT_MS);
  });

  it("encurta o disparo para caber no lease de 55 s", () => {
    expect(blastCronTriggerTimeoutMs(0, 35_000)).toBe(17_000);
  });

  it("adia o disparo quando restam menos de 5 s úteis", () => {
    expect(blastCronTriggerTimeoutMs(0, 47_000)).toBe(5_000);
    expect(blastCronTriggerTimeoutMs(0, 47_001)).toBeNull();
    expect(blastCronTriggerTimeoutMs(0, 60_000)).toBeNull();
  });
});
