import {
  corsHeaders as buildCorsHeaders,
  errorResponse,
  handlePreflight,
  requirePlatformAdmin,
  fetchWithTimeout,
} from "../_shared/request-security.ts";

const NAME_KEYS = ["name", "instanceName", "instance", "id", "Name"];
const TOKEN_KEYS = [
  "token",
  "Token",
  "apikey",
  "apiKey",
  "instanceToken",
  "apiToken",
  "instanceApiToken",
];
const STATUS_KEYS = ["status", "state", "connectionStatus", "Status"];
const PROFILE_KEYS = ["profileName", "profile_name", "owner", "ownerJid", "wid"];

function pick(obj: any, keys: string[]) {
  for (const k of keys) {
    if (obj && obj[k] != null && obj[k] !== "") return obj[k];
  }
  return null;
}

Deno.serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    // Lists every instance on the provider account (all franchises), so only
    // the Super Admin may see it.
    await requirePlatformAdmin(req);

    const uazapiUrl = Deno.env.get("UAZAPI_URL");
    const adminToken = Deno.env.get("UAZAPI_ADMIN_TOKEN");

    if (!uazapiUrl || !adminToken) {
      return new Response(
        JSON.stringify({ error: "UAZAPI_URL ou UAZAPI_ADMIN_TOKEN não configurados" }),
        { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    const baseUrl = uazapiUrl.replace(/\/+$/, "");
    const candidatePaths = ["/instance/all", "/instance/list", "/instances", "/admin/instances"];

    let raw: any = null;
    let usedPath = "";
    const tried: { path: string; status: number | string }[] = [];

    for (const p of candidatePaths) {
      try {
        const r = await fetchWithTimeout(
          `${baseUrl}${p}`,
          {
            method: "GET",
            headers: { "Content-Type": "application/json", admintoken: adminToken },
          },
          15_000,
        );
        tried.push({ path: p, status: r.status });
        if (r.ok) {
          raw = await r.json().catch(() => null);
          usedPath = p;
          break;
        }
      } catch (e) {
        tried.push({ path: p, status: (e as Error).message });
      }
    }

    if (raw == null) {
      return new Response(
        JSON.stringify({ error: "Uazapi não respondeu em nenhum endpoint conhecido", tried }),
        { status: 502, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    const list: any[] = Array.isArray(raw)
      ? raw
      : raw.instances || raw.data || raw.result || raw.items || [];

    const instances = list
      .map((it: any) => ({
        name: String(pick(it, NAME_KEYS) || ""),
        status: String(pick(it, STATUS_KEYS) || "unknown"),
        profileName: (pick(it, PROFILE_KEYS) as string | null) ?? null,
      }))
      .filter((i: any) => i.name);

    return new Response(JSON.stringify({ instances }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (err) {
    return errorResponse(req, err);
  }
});
