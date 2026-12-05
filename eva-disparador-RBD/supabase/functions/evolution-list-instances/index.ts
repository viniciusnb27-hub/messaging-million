import {
  corsHeaders as buildCorsHeaders,
  errorResponse,
  handlePreflight,
  requirePlatformAdmin,
  fetchWithTimeout,
} from "../_shared/request-security.ts";

Deno.serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    // Lists every instance on the provider account (all franchises), so only
    // the Super Admin may see it.
    await requirePlatformAdmin(req);

    const envUrl = Deno.env.get("EVOLUTION_URL");
    const apiKey = Deno.env.get("EVOLUTION_API_KEY");
    if (!envUrl || !apiKey) {
      return new Response(
        JSON.stringify({ error: "EVOLUTION_URL ou EVOLUTION_API_KEY não configurado" }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }
    const baseUrl = envUrl.replace(/\/+$/, "");

    // Try known Evolution endpoints across versions and common reverse-proxy prefixes.
    // Some installs serve the API at the root, others under /manager or /api.
    const candidatePaths = [
      "/instance/fetchInstances",
      "/manager/instance/fetchInstances",
      "/api/instance/fetchInstances",
      "/instance/list",
    ];

    // Try configured URL first; if user set http://, also try https:// fallback.
    const baseCandidates = [baseUrl];
    if (baseUrl.startsWith("http://")) {
      baseCandidates.push("https://" + baseUrl.slice("http://".length));
    }

    let res: Response | null = null;
    let raw = "";
    let lastStatus = 0;
    let lastError = "";
    let usedUrl = "";
    const tried: string[] = [];

    outer: for (const base of baseCandidates) {
      for (const path of candidatePaths) {
        const url = `${base}${path}`;
        tried.push(url);
        usedUrl = url;
        try {
          const r = await fetchWithTimeout(
            url,
            {
              headers: { apikey: apiKey, "Content-Type": "application/json" },
            },
            15_000,
          );
          const text = await r.text();
          if (r.ok) {
            res = r;
            raw = text;
            break outer;
          }
          lastStatus = r.status;
          raw = text;
          if (r.status === 401 || r.status === 403) break outer;
        } catch (e) {
          lastError = (e as Error).message;
          // network/DNS error — try next candidate
        }
      }
    }
    if (!res) {
      const isDns = /dns error|name resolution|ENOTFOUND/i.test(lastError);
      return new Response(
        JSON.stringify({
          error: lastStatus
            ? `Evolution ${lastStatus}`
            : lastError || "Falha ao conectar ao Evolution",
          hint: isDns
            ? "DNS não resolveu o host de EVOLUTION_URL. Confirme o domínio (sem typos), se ele é público (sem VPN/firewall) e se inclui https://."
            : lastStatus === 404
              ? "Nenhum endpoint de listagem encontrado. Verifique se EVOLUTION_URL aponta para a raiz da API (ex.: https://seu-host) e não para /manager."
              : lastStatus === 401 || lastStatus === 403
                ? "Credencial inválida. Verifique EVOLUTION_API_KEY (apikey global)."
                : undefined,
        }),
        { status: 502, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    let json: any = [];
    try {
      json = raw ? JSON.parse(raw) : [];
    } catch {
      json = [];
    }

    const list = Array.isArray(json) ? json : Array.isArray(json?.instances) ? json.instances : [];

    const instances = list
      .map((item: any) => {
        // Evolution v2: top-level fields. Evolution v1: nested under .instance / .hash
        const inst = item.instance ?? item;
        const name = inst.name ?? inst.instanceName ?? item.name ?? null;
        const status = inst.connectionStatus ?? inst.state ?? inst.status ?? "unknown";
        const profileName = inst.profileName ?? inst.profile_name ?? null;
        const ownerJid = inst.ownerJid ?? inst.owner ?? null;
        return { name, status, profileName, ownerJid };
      })
      .filter((i: any) => i.name);

    return new Response(JSON.stringify({ instances }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (err) {
    return errorResponse(req, err);
  }
});
