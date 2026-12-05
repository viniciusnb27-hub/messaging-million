import "server-only";

import { isAcademyDatabaseConfigured, query } from "@/lib/db/client";

type Bucket = {
  count: number;
  resetAt: number;
};

const buckets = new Map<string, Bucket>();

export function getClientIp(request: Request) {
  return request.headers.get("x-real-ip") ?? request.headers.get("cf-connecting-ip") ?? "unknown";
}

function checkMemoryRateLimit(key: string, limit: number, windowMs: number) {
  const now = Date.now();
  const current = buckets.get(key);
  if (!current || current.resetAt <= now) {
    buckets.set(key, { count: 1, resetAt: now + windowMs });
    return { allowed: true, remaining: limit - 1, resetAt: now + windowMs, degraded: false };
  }

  current.count += 1;
  buckets.set(key, current);
  return {
    allowed: current.count <= limit,
    remaining: Math.max(0, limit - current.count),
    resetAt: current.resetAt,
    degraded: false,
  };
}

export async function checkRateLimit(key: string, limit: number, windowMs: number) {
  if (!isAcademyDatabaseConfigured()) {
    return checkMemoryRateLimit(key, limit, windowMs);
  }

  try {
    const resetAt = new Date(Date.now() + windowMs);
    const result = await query<{ count: number; reset_at: Date }>(
      `INSERT INTO rate_limit_buckets (key, count, reset_at)
       VALUES ($1, 1, $2)
       ON CONFLICT (key) DO UPDATE SET
        count = CASE
          WHEN rate_limit_buckets.reset_at <= now() THEN 1
          ELSE rate_limit_buckets.count + 1
        END,
        reset_at = CASE
          WHEN rate_limit_buckets.reset_at <= now() THEN EXCLUDED.reset_at
          ELSE rate_limit_buckets.reset_at
        END
       RETURNING count, reset_at`,
      [key, resetAt]
    );
    const row = result.rows[0];
    const count = Number(row?.count ?? 1);
    const resetTime = row?.reset_at ? new Date(row.reset_at).getTime() : resetAt.getTime();
    return {
      allowed: count <= limit,
      remaining: Math.max(0, limit - count),
      resetAt: resetTime,
      degraded: false,
    };
  } catch {
    return { ...checkMemoryRateLimit(key, limit, windowMs), degraded: true };
  }
}

export function rateLimitResponse(resetAt: number) {
  return Response.json(
    { error: "Muitas tentativas. Aguarde alguns minutos e tente novamente." },
    {
      status: 429,
      headers: { "retry-after": String(Math.ceil(Math.max(0, resetAt - Date.now()) / 1000)) },
    }
  );
}
