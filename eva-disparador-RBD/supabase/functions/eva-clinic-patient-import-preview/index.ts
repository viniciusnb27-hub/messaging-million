import { sha256Hex as hash } from "../_shared/hash.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import { approvedClinicProviderBaseUrl } from "../_shared/clinic-readiness.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const schema = z
  .object({ empresa_id: z.string().uuid(), page: z.number().int().min(1).max(20) })
  .strict();
const PAGE_SIZE = 50;
const text = (v: unknown) => (typeof v === "string" ? v.trim() : "");

function approvedPageLink(value: unknown, base: string) {
  if (value === null) return true;
  if (typeof value !== "string" || !value.trim()) return false;
  try {
    const link = new URL(value);
    const approved = new URL(base);
    return (
      link.protocol === "https:" &&
      link.origin === approved.origin &&
      !link.username &&
      !link.password &&
      !link.hash
    );
  } catch {
    return false;
  }
}

function paginatedResults(value: unknown, base: string) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const page = value as Record<string, unknown>;
  if (
    !Number.isSafeInteger(page.count) ||
    (page.count as number) < 0 ||
    !Array.isArray(page.results) ||
    page.results.length > PAGE_SIZE ||
    page.results.length > (page.count as number) ||
    !approvedPageLink(page.next, base) ||
    !approvedPageLink(page.previous, base)
  )
    return null;
  return {
    count: page.count as number,
    next: page.next as string | null,
    previous: page.previous as string | null,
    results: page.results,
  };
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const user = createUserClient(request);
    const { data: snapshot, error: accessError } = await user.rpc("eva_clinic_admin_snapshot", {
      p_empresa_id: input.empresa_id,
      p_product_code: "MOBIMEDICAL",
    });
    if (accessError || !snapshot)
      return jsonResponse(request, 403, { ok: false, code: "forbidden" });
    const cfg: any = (snapshot as any).config ?? null;
    const agentId = cfg?.default_agent_id;
    const base = cfg?.base_url;
    if (
      !cfg ||
      cfg.empresa_id !== input.empresa_id ||
      cfg.provider_key !== "MOBIMEDICAL" ||
      !z
        .string()
        .uuid()
        .safeParse((snapshot as any).productId).success ||
      cfg.product_id !== (snapshot as any).productId ||
      cfg.enabled !== true ||
      !z.string().uuid().safeParse(agentId).success ||
      !approvedClinicProviderBaseUrl(base)
    )
      return jsonResponse(request, 409, { ok: false, code: "provider_not_ready" });
    const service = createServiceClient();
    const { data: agent, error: agentError } = await service
      .from("agents")
      .select("id")
      .eq("id", agentId)
      .eq("empresa_id", input.empresa_id)
      .eq("status", "active")
      .maybeSingle();
    if (agentError || !agent?.id)
      return jsonResponse(request, 409, { ok: false, code: "provider_not_ready" });
    let providerConfig: mobmedical.MedicalConfig;
    try {
      providerConfig = mobmedical.getMedicalConfigFromEnv(base);
    } catch {
      return jsonResponse(request, 409, { ok: false, code: "provider_not_ready" });
    }
    const raw: any = await mobmedical.filterPatients(
      { page: input.page, page_size: PAGE_SIZE },
      providerConfig,
    );
    const providerPage = paginatedResults(raw, base);
    if (!providerPage)
      return jsonResponse(request, 502, { ok: false, code: "provider_shape_unsupported" });
    const hasMore = providerPage.next !== null || providerPage.count > input.page * PAGE_SIZE;
    const truncated = hasMore || providerPage.count > providerPage.results.length;
    const patients = await Promise.all(
      providerPage.results.map(async (row: any) => {
        const rawId = row?.id ?? row?.patient_id;
        const id =
          typeof rawId === "number" && Number.isSafeInteger(rawId) && rawId >= 0
            ? String(rawId)
            : text(rawId);
        const name = text(row?.name ?? row?.full_name);
        const doc = text(row?.cpf).replace(/[.\-\s]/g, "");
        if (!id || id.length > 128 || /[\p{Cc}]/u.test(id) || !name || name.length > 200)
          throw new HttpError(
            502,
            "provider_shape_unsupported",
            "Formato de cadastro do provedor não suportado.",
          );
        // Dependents and foreign records may legitimately omit CPF. They are
        // visible only as a non-importable review item; no raw document or
        // fallback identity is emitted and no otherwise valid page is lost.
        if (!/^\d{11}$/.test(doc))
          return {
            sourceIdentity: { provider: "MOBIMEDICAL", id },
            name,
            documentLast4: null,
            documentHash: null,
            ambiguous: true,
            reviewStatus: "REVIEW_REQUIRED",
            imported: false,
          };
        return {
          sourceIdentity: { provider: "MOBIMEDICAL", id },
          name,
          documentLast4: doc.slice(-4),
          documentHash: await hash(`${input.empresa_id}:${doc}`),
          ambiguous: false,
          reviewStatus: null,
          imported: false,
        };
      }),
    );
    return jsonResponse(request, 200, {
      ok: true,
      page: input.page,
      patients,
      count: providerPage.count,
      hasMore,
      truncated,
      providerRead: true,
      externalEffects: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
