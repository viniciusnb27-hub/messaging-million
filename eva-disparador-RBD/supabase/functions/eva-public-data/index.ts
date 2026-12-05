import {
  createServiceClient,
  errorResponse,
  fetchWithTimeout,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requireEmpresaCapability,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  cacheAgeSeconds,
  cacheState,
  cacheUsableForRequirement,
  CircuitBreaker,
  isTransient,
  retryDelayMs,
  type CacheEntry,
} from "../_shared/public-data/cache.ts";
import { assertCapability, POLICIES, resolveConflict } from "../_shared/public-data/policies.ts";
import { assertFixedEndpoint, type PublicDataCapability } from "../_shared/public-data/provider.ts";
import { cnpjDigits, cepDigits, dddDigits, normalize } from "../_shared/public-data/normalize.ts";
import { lookupCofreCompany } from "../_shared/cofre-cnpj.ts";
import { authenticateS2S, S2SRequestError } from "../_shared/super-gestor-s2s.ts";
import { hmacSha256Hex, sha256Hex } from "../_shared/hash.ts";

const schema = z.object({
  empresa_id: z.string().uuid(),
  capability: z.string(),
  input: z.record(z.string(), z.unknown()),
  trace_id: z.string().trim().min(8).max(128).optional(),
  freshness_requirement: z.enum(["fresh", "allow_stale", "live"]).optional(),
  mode: z.enum(["LIVE_READ", "CACHE_ONLY", "DISABLED", "FIXTURE_ONLY"]).optional(),
});

// S2S callers use the same capability/input envelope as Trusted Data. Tenant
// and organization identify the EVA-side allowlisted link in place of empresa_id.
const s2sSchema = z
  .object({
    tenant_slug: z.string().regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/),
    organization_id: z.string().uuid(),
    actor_id: z.string().trim().min(1).max(128),
    capability: z.literal("company.cnpj.lookup"),
    input: z.object({ cnpj: z.string().trim().min(1).max(32) }).strict(),
    trace_id: z.string().trim().min(8).max(128).optional(),
    freshness_requirement: z.enum(["fresh", "allow_stale", "live"]).optional(),
    mode: z.enum(["LIVE_READ", "CACHE_ONLY", "DISABLED", "FIXTURE_ONLY"]).optional(),
  })
  .strict();

type S2SBody = z.infer<typeof s2sSchema>;
type S2SContext = {
  tenantSlug: string;
  organizationId: string;
  actorId: string;
  requestId: string;
  cnpjFingerprint: string;
  cnpjLast4: string;
  linkId?: string;
  empresaId?: string;
};

function requiredS2SSecret(): string {
  const secret = Deno.env.get("YATTA_SG_CNPJ_LOOKUP_HMAC_SECRET")?.trim();
  if (!secret || new TextEncoder().encode(secret).byteLength < 32) {
    throw new HttpError(
      503,
      "s2s_not_configured",
      "A integração segura ainda não está configurada.",
    );
  }
  return secret;
}

async function recordS2SAudit(
  db: ReturnType<typeof createServiceClient>,
  context: S2SContext,
  outcome: "DENIED" | "NOT_FOUND" | "PROVIDER_ERROR" | "SUCCESS",
  metadata: Record<string, unknown> = {},
): Promise<void> {
  const { error } = await db.rpc("sg_record_company_lookup_audit", {
    p_request_id: context.requestId,
    p_tenant_slug: context.tenantSlug,
    p_organization_id: context.organizationId,
    p_actor_id: context.actorId,
    p_cnpj_fingerprint: context.cnpjFingerprint,
    p_cnpj_last4: context.cnpjLast4,
    p_link_id: context.linkId ?? null,
    p_empresa_id: context.empresaId ?? null,
    p_outcome: outcome,
    p_metadata: metadata,
  });
  if (error) {
    throw new HttpError(503, "lookup_audit_unavailable", "A consulta não pôde ser registrada.");
  }
}

const breakers = new Map<string, CircuitBreaker>();
const memoryCache = new Map<string, CacheEntry>();
function breakerFor(key: string) {
  const existing = breakers.get(key);
  if (existing) return existing;
  const created = new CircuitBreaker();
  breakers.set(key, created);
  return created;
}
function requestId() {
  return crypto.randomUUID();
}
async function subjectHash(value: string) {
  return (await sha256Hex(value)).slice(0, 32);
}
function inputFor(capability: PublicDataCapability, input: Record<string, unknown>) {
  if (capability === "company.cnpj.lookup") {
    try {
      return { cnpj: cnpjDigits(String(input.cnpj ?? "")) };
    } catch {
      throw new HttpError(400, "invalid_cnpj", "Informe um CNPJ válido com 14 posições.");
    }
  }
  if (capability === "postal.cep.lookup_v2") return { cep: cepDigits(String(input.cep ?? "")) };
  if (capability === "geo.ddd") return { ddd: dddDigits(String(input.ddd ?? "")) };
  return input;
}
function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

async function brasilApiLookup(
  capability: PublicDataCapability,
  input: Record<string, unknown>,
  breaker: CircuitBreaker,
) {
  const endpoint = assertFixedEndpoint(capability, input);
  let lastStatus = 0;
  for (let attempt = 0; attempt <= 2; attempt += 1) {
    try {
      const response = await fetchWithTimeout(
        `https://brasilapi.com.br${endpoint}`,
        { headers: { accept: "application/json" } },
        8_000,
      );
      lastStatus = response.status;
      if (response.ok) {
        breaker.success();
        return { value: normalize(capability, await response.json()), endpoint };
      }
      if (!isTransient(response.status) || attempt === 2) break;
    } catch (error) {
      if (attempt === 2) {
        breaker.failure();
        throw error;
      }
      breaker.failure();
    }
    await new Promise((resolve) => setTimeout(resolve, retryDelayMs(attempt)));
  }
  if (lastStatus === 404)
    throw new HttpError(404, "brasilapi_not_found", "Fonte pública não encontrou o registro.");
  breaker.failure();
  throw new HttpError(
    502,
    "brasilapi_lookup_failed",
    "Fonte pública indisponível para esta consulta.",
  );
}

async function persistEvidence(
  db: ReturnType<typeof createServiceClient>,
  args: {
    evidenceId: string;
    empresaId: string;
    capability: PublicDataCapability;
    subjectHash: string;
    provider: string;
    authority: string;
    retrievedAt: string;
    freshUntil: string;
    traceId: string;
    conflicts: unknown[];
    warnings: string[];
  },
) {
  // Upsert by evidence_id through a service-role RPC (private schema is not exposed).
  const { error } = await db.rpc("eva_public_data_record_provenance", {
    p_row: {
      evidence_id: args.evidenceId,
      empresa_id: args.empresaId,
      capability: args.capability,
      subject_hash: args.subjectHash,
      source_class:
        args.provider === "YATTA_COFRE_CNPJ"
          ? "YATTA_INTERNAL_AUTHORITATIVE"
          : "TRUSTED_EXTERNAL_REFERENCE",
      source_id: args.provider,
      authority: args.authority,
      retrieved_at: args.retrievedAt,
      fresh_until: args.freshUntil,
      normalization_version: "trusted-public-data.v1",
      confidence:
        args.provider === "YATTA_COFRE_CNPJ" ? "AUTHORITATIVE_SOURCE_PROXY" : "TRUSTED_AGGREGATOR",
      trace_id: args.traceId,
      conflicts: args.conflicts,
      warnings: args.warnings,
    },
  });
  if (error)
    throw new HttpError(
      503,
      "evidence_registry_unavailable",
      "Não foi possível registrar a proveniência da consulta.",
    );
}

async function persistNormalizedCache(
  db: ReturnType<typeof createServiceClient>,
  args: {
    empresaId: string;
    capability: PublicDataCapability;
    subjectHash: string;
    normalizedValue: Record<string, unknown> | unknown[];
    evidenceId: string;
    sourceId: string;
    retrievedAt: string;
    freshUntil: string;
  },
) {
  // Upsert by (empresa_id, capability, subject_hash) through a service-role RPC.
  const { error } = await db.rpc("eva_public_data_store_cache", {
    p_row: {
      empresa_id: args.empresaId,
      capability: args.capability,
      subject_hash: args.subjectHash,
      normalized_value: args.normalizedValue,
      evidence_id: args.evidenceId,
      source_id: args.sourceId,
      retrieved_at: args.retrievedAt,
      fresh_until: args.freshUntil,
      stale_until: null,
      updated_at: args.retrievedAt,
    },
  });
  if (error)
    throw new HttpError(
      503,
      "normalized_cache_unavailable",
      "Não foi possível persistir a resposta pública normalizada.",
    );
}

async function yattaCnpjLookup(
  request: Request,
  empresaId: string,
  cnpj: string,
  s2sDb?: ReturnType<typeof createServiceClient>,
) {
  if (s2sDb) return lookupCofreCompany(s2sDb, cnpj);
  const baseUrl = Deno.env.get("SUPABASE_URL")?.trim().replace(/\/$/, "");
  if (!baseUrl)
    throw new HttpError(
      503,
      "yatta_cnpj_unavailable",
      "A autoridade CNPJ Yatta não está configurada.",
    );
  const response = await fetchWithTimeout(
    `${baseUrl}/functions/v1/cofre-cnpj-lookup`,
    {
      method: "POST",
      headers: {
        authorization: request.headers.get("authorization") ?? "",
        apikey: Deno.env.get("SUPABASE_ANON_KEY") ?? "",
        "content-type": "application/json",
      },
      body: JSON.stringify({ empresa_id: empresaId, cnpj }),
    },
    12_000,
  );
  const payload = (await response.json().catch(() => null)) as { data?: unknown } | null;
  if (response.status === 404) return null;
  if (!response.ok || !payload?.data)
    throw new HttpError(
      503,
      "yatta_cnpj_unavailable",
      "A autoridade CNPJ Yatta não está disponível.",
    );
  return payload.data;
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  const currentRequestId = requestId();
  let s2sDb: ReturnType<typeof createServiceClient> | null = null;
  let s2sAudit: S2SContext | null = null;
  let s2sAuditRecorded = false;
  try {
    requirePost(request);
    let signed: { body: S2SBody } | null = null;
    try {
      signed = await authenticateS2S<S2SBody>(request, {
        getSecret: requiredS2SSecret,
        parseBody(value) {
          const result = s2sSchema.safeParse(value);
          if (!result.success)
            throw new S2SRequestError(400, "invalid_payload", "Payload S2S inválido.");
          return result.data;
        },
        consumeNonce: async (nonce, signedAt) => {
          const nonceDb = createServiceClient();
          const { data: nonceAccepted, error: nonceError } = await nonceDb.rpc(
            "sg_consume_company_lookup_nonce",
            { p_nonce: nonce, p_signed_at: signedAt.toISOString() },
          );
          if (nonceError)
            throw new HttpError(
              503,
              "replay_guard_unavailable",
              "Não foi possível validar a solicitação.",
            );
          if (nonceAccepted === false || nonceAccepted === "false") return false;
          if (nonceAccepted === true || nonceAccepted === "true") return true;
          throw new HttpError(
            503,
            "replay_guard_unavailable",
            "Não foi possível validar a solicitação.",
          );
        },
      });
    } catch (error) {
      if (error instanceof S2SRequestError)
        throw new HttpError(error.status, error.code, error.message);
      throw error;
    }
    let actorUserId: string | undefined;
    let body: z.infer<typeof schema>;

    if (signed) {
      s2sDb = createServiceClient();
      const { body: s2sBody } = signed;
      const cnpjForAudit = inputFor(s2sBody.capability, s2sBody.input).cnpj as string;
      const secret = requiredS2SSecret();
      s2sAudit = {
        tenantSlug: s2sBody.tenant_slug,
        organizationId: s2sBody.organization_id.toLowerCase(),
        actorId: s2sBody.actor_id,
        requestId: currentRequestId,
        cnpjFingerprint: await hmacSha256Hex(secret, `company.cnpj.lookup\n${cnpjForAudit}`),
        cnpjLast4: cnpjForAudit.length >= 4 ? cnpjForAudit.slice(-4) : "0000",
      };
      const { data: link, error: linkError } = await s2sDb.rpc("sg_resolve_company_lookup_link", {
        p_tenant_slug: s2sAudit.tenantSlug,
        p_organization_id: s2sAudit.organizationId,
      });
      if (linkError)
        throw new HttpError(503, "tenant_link_unavailable", "Não foi possível validar o tenant.");
      const linkRecord =
        link && typeof link === "object" && !Array.isArray(link)
          ? (link as Record<string, unknown>)
          : null;
      if (!linkRecord || typeof linkRecord.empresa_id !== "string") {
        await recordS2SAudit(s2sDb, s2sAudit, "DENIED", {
          errorCode: "company_lookup_not_enabled",
        });
        s2sAuditRecorded = true;
        throw new HttpError(
          403,
          "company_lookup_not_enabled",
          "Consulta não habilitada para este tenant.",
        );
      }
      if (typeof linkRecord.id === "string") s2sAudit.linkId = linkRecord.id;
      s2sAudit.empresaId = linkRecord.empresa_id;

      const parsedBody = schema.safeParse({
        empresa_id: linkRecord.empresa_id,
        capability: s2sBody.capability,
        input: { cnpj: cnpjForAudit },
        trace_id: s2sBody.trace_id,
        freshness_requirement: s2sBody.freshness_requirement,
        mode: s2sBody.mode,
      });
      if (!parsedBody.success) {
        await recordS2SAudit(s2sDb, s2sAudit, "DENIED", { errorCode: "invalid_payload" });
        s2sAuditRecorded = true;
        throw new HttpError(400, "invalid_payload", "Payload S2S inválido.");
      }
      body = parsedBody.data;
    } else {
      const user = await requireUser(request);
      const claimedActor = request.headers.get("x-eva-mcp-actor-id")?.trim();
      if (claimedActor && claimedActor !== user.id)
        throw new HttpError(
          403,
          "actor_context_mismatch",
          "O actor MCP não corresponde ao usuário autenticado.",
        );
      body = await readValidatedJson(request, schema);
      actorUserId = user.id;
    }

    assertCapability(body.capability);
    // body.capability é a consulta pedida (CNPJ, CEP, DDD), não uma permissão.
    // Quem consulta pelo usuário precisa da permissão da central de integrações.
    if (!signed) await requireEmpresaCapability(request, body.empresa_id, "integrations.read");
    const capability = body.capability;
    const input = inputFor(capability, body.input);
    const policy = POLICIES[capability];
    const traceId = body.trace_id ?? requestId();
    const configuredSecondaryMode = Deno.env.get("EVA_CNPJ_SECONDARY_MODE")?.trim();
    const secondaryMode =
      capability === "company.cnpj.lookup" &&
      (configuredSecondaryMode === "enrich" || configuredSecondaryMode === "fallback")
        ? configuredSecondaryMode
        : "disabled";
    const key = `${body.empresa_id}:${capability}:${JSON.stringify(input)}`;
    const cached = memoryCache.get(key);
    const nowMs = Date.now();
    const state = cacheState(cached ?? null, nowMs, policy.staleAllowed);
    const circuit = breakerFor(`${body.empresa_id}:${capability}`);
    const cacheUsable = cached && cacheUsableForRequirement(state, body.freshness_requirement);
    if (body.mode === "DISABLED")
      throw new HttpError(
        503,
        "provider_disabled",
        "Trusted Public Data está temporariamente desabilitado.",
      );
    if (body.mode === "FIXTURE_ONLY")
      throw new HttpError(
        503,
        "fixture_mode_unavailable",
        "Fixtures são executadas no laboratório, não no gateway live.",
      );
    if (cacheUsable) {
      const responseBody = {
        data: cached.value,
        metadata: {
          request_id: currentRequestId,
          trace_id: traceId,
          capability,
          provider: policy.primary,
          authority: policy.primary,
          cache_status: state === "FRESH" ? "HIT" : "STALE",
          cache_age_seconds: cacheAgeSeconds(cached, nowMs),
          freshness_class: state === "FRESH" ? "FRESH_CACHE" : "STALE_ALLOWED",
          evidence_id: cached.evidenceId ?? `cache:${key}`,
          confidence_class:
            policy.sourceClass === "YATTA_INTERNAL_AUTHORITATIVE"
              ? "AUTHORITATIVE_SOURCE_PROXY"
              : "TRUSTED_AGGREGATOR",
          normalization_version: "trusted-public-data.v1",
          source_reference: policy.primary,
          warnings: state === "STALE_ALLOWED" ? ["stale_cache"] : [],
          conflicts: [],
        },
      };
      if (s2sAudit && s2sDb) {
        await recordS2SAudit(s2sDb, s2sAudit, "SUCCESS", {
          source: "YATTA_COFRE_CNPJ",
          cacheStatus: state === "FRESH" ? "HIT" : "STALE",
          evidenceId: cached.evidenceId ?? `cache:${key}`,
          traceId,
        });
        s2sAuditRecorded = true;
      }
      return jsonResponse(request, 200, responseBody);
    }
    if (body.mode === "CACHE_ONLY" || circuit.isOpen())
      throw new HttpError(
        503,
        "cache_or_circuit_unavailable",
        "Nenhum dado fresco está disponível.",
      );

    const db = s2sDb ?? createServiceClient();
    let normalized: Record<string, unknown> | unknown[] | undefined;
    let provider = policy.primary;
    let endpoint: string | null = null;
    let conflict: ReturnType<typeof resolveConflict> | null = null;
    const warnings: string[] = [];
    if (capability === "company.cnpj.lookup") {
      const yattaPayload = await yattaCnpjLookup(
        request,
        body.empresa_id,
        String(input.cnpj ?? ""),
        s2sDb ?? undefined,
      );
      if (yattaPayload) {
        normalized = normalize(capability, yattaPayload);
        if (secondaryMode === "enrich")
          try {
            const secondary = await brasilApiLookup(capability, input, circuit);
            const primaryRecord = asRecord(normalized);
            const secondaryRecord = asRecord(secondary.value);
            if (primaryRecord && secondaryRecord)
              conflict = resolveConflict(primaryRecord, secondaryRecord);
            if (conflict?.state !== "MATCH") warnings.push("secondary_conflict_primary_retained");
          } catch {
            warnings.push("secondary_enrichment_unavailable");
          }
      } else {
        if (secondaryMode !== "fallback")
          throw new HttpError(404, "cnpj_not_found", "CNPJ não encontrado na base Yatta.");
        warnings.push("yatta_cnpj_not_found_external_fallback");
      }
      if (!normalized) {
        const secondary = await brasilApiLookup(capability, input, circuit);
        normalized = secondary.value;
        endpoint = secondary.endpoint;
        provider = "BRASILAPI";
        warnings.push("external_fallback_is_secondary_only");
      }
    } else {
      const secondary = await brasilApiLookup(capability, input, circuit);
      normalized = secondary.value;
      endpoint = secondary.endpoint;
    }

    if (!normalized)
      throw new HttpError(
        503,
        "trusted_data_unavailable",
        "Trusted Data não conseguiu produzir uma resposta normalizada.",
      );
    const retrievedAt = new Date().toISOString();
    const freshUntilMs = Date.now() + policy.ttl * 1000;
    const freshUntil = new Date(freshUntilMs).toISOString();
    const hash = await subjectHash(key);
    const evidenceId = `evidence:${capability}:${hash}`;
    const conflicts = conflict?.conflicts ?? [];
    await persistEvidence(db, {
      evidenceId,
      empresaId: body.empresa_id,
      capability,
      subjectHash: hash,
      provider,
      authority: provider === "YATTA_COFRE_CNPJ" ? policy.primary : "BRASILAPI_SECONDARY_ONLY",
      retrievedAt,
      freshUntil,
      traceId,
      conflicts,
      warnings,
    });
    await persistNormalizedCache(db, {
      empresaId: body.empresa_id,
      capability,
      subjectHash: hash,
      normalizedValue: normalized,
      evidenceId,
      sourceId: provider,
      retrievedAt,
      freshUntil,
    });
    memoryCache.set(key, {
      value: normalized,
      storedAt: Date.now(),
      freshUntil: freshUntilMs,
      evidenceId,
    });
    if (s2sAudit && s2sDb) {
      await recordS2SAudit(s2sDb, s2sAudit, "SUCCESS", {
        source: provider,
        cacheStatus: "MISS",
        evidenceId,
        traceId,
        retrievedAt,
      });
      s2sAuditRecorded = true;
    }
    return jsonResponse(request, 200, {
      data: normalized,
      metadata: {
        request_id: currentRequestId,
        trace_id: traceId,
        capability,
        provider,
        provider_endpoint: endpoint,
        authority: provider === "YATTA_COFRE_CNPJ" ? policy.primary : "BRASILAPI_SECONDARY_ONLY",
        primary_authority: policy.primary,
        cache_status: "MISS",
        cache_age_seconds: 0,
        freshness_class: "LIVE",
        confidence_class:
          provider === "YATTA_COFRE_CNPJ" ? "AUTHORITATIVE_SOURCE_PROXY" : "TRUSTED_AGGREGATOR",
        normalization_version: "trusted-public-data.v1",
        source_reference: provider,
        evidence_id: evidenceId,
        conflicts,
        warnings,
        secondary_sources_used:
          capability === "company.cnpj.lookup" && secondaryMode !== "disabled" ? ["BRASILAPI"] : [],
      },
      ...(s2sAudit ? {} : { actor_user_id: actorUserId }),
    });
  } catch (error) {
    let responseError = error;
    if (s2sAudit && s2sDb && !s2sAuditRecorded) {
      try {
        const outcome =
          error instanceof HttpError && error.code === "cnpj_not_found"
            ? "NOT_FOUND"
            : "PROVIDER_ERROR";
        await recordS2SAudit(s2sDb, s2sAudit, outcome, {
          source: "YATTA_COFRE_CNPJ",
          errorCode: error instanceof HttpError ? error.code : "trusted_data_error",
        });
        s2sAuditRecorded = true;
      } catch (auditError) {
        responseError = auditError;
      }
    }
    return errorResponse(request, responseError);
  }
});
