import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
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

const inputSchema = z.discriminatedUnion("operation", [
  z.object({ operation: z.literal("readiness") }),
  z.object({ operation: z.literal("oauth_start") }),
  z.object({
    operation: z.literal("candidate_create"),
    empresa_id: z.string().uuid(),
    product_id: z.string().uuid(),
    source_event_id: z.string().regex(/^[a-z][a-z0-9_:.\-/]{2,159}$/),
    sensitive_domain: z.enum([
      "price",
      "commission",
      "policy",
      "security",
      "product",
      "finance",
      "identity",
      "tenant_capability",
      "consent",
      "privacy",
      "business_rule",
    ]),
    rule_key: z.string().regex(/^[a-z][a-z0-9_:.\-/]{2,159}$/),
    source_version: z.string().min(1).max(200),
    source_hash: z.string().regex(/^[a-f0-9]{64}$/),
    proposed_hash: z.string().regex(/^[a-f0-9]{64}$/),
    diff: z.record(z.string(), z.unknown()),
  }),
]);

const readiness = () => {
  const configured = [
    Deno.env.get("NOTION_OAUTH_CLIENT_ID"),
    Deno.env.get("NOTION_OAUTH_CLIENT_SECRET"),
    Deno.env.get("NOTION_OAUTH_REDIRECT_URI"),
  ].every((value) => Boolean(value?.trim()));
  return {
    state: configured ? "CONFIGURED_AWAITING_USER_AUTH" : "EXTERNAL_AUTH_PENDING",
    serverSideOnly: true,
    oauthStartAllowed: false,
    providerNetworkAllowed: false,
    externalEffects: false,
  };
};

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);

    if (input.operation === "readiness") return jsonResponse(request, 200, readiness());
    if (input.operation === "oauth_start") {
      throw new HttpError(
        503,
        "notion_external_auth_pending",
        "A autorização OAuth do workspace Notion exige ação externa explícita e não foi iniciada.",
      );
    }

    const userClient = createUserClient(request);
    const { data, error } = await userClient.rpc("eva_notion_candidate_change_create", {
      p_empresa_id: input.empresa_id,
      p_product_id: input.product_id,
      p_source_event_id: input.source_event_id,
      p_sensitive_domain: input.sensitive_domain,
      p_rule_key: input.rule_key,
      p_source_version: input.source_version,
      p_source_hash: input.source_hash,
      p_proposed_hash: input.proposed_hash,
      p_diff: input.diff,
    });
    if (error) throw error;
    return jsonResponse(request, 201, { candidate: data, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
