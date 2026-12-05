import "server-only";

const MUTATING_METHODS = new Set(["POST", "PUT", "PATCH", "DELETE"]);

function configuredOrigins() {
  return (process.env.ACADEMY_ALLOWED_ORIGINS ?? "")
    .split(",")
    .map((origin) => origin.trim())
    .filter(Boolean);
}

function forwardedOrigin(request: Request) {
  if (process.env.ACADEMY_TRUST_PROXY !== "true") return null;
  const forwardedHost = request.headers.get("x-forwarded-host")?.split(",")[0]?.trim();
  const forwardedProto = request.headers.get("x-forwarded-proto")?.split(",")[0]?.trim().toLowerCase();
  if (!forwardedHost || (forwardedProto !== "http" && forwardedProto !== "https")) return null;
  try {
    return new URL(`${forwardedProto}://${forwardedHost}`).origin;
  } catch {
    return null;
  }
}

export function validateRequestOrigin(request: Request) {
  if (!MUTATING_METHODS.has(request.method) || process.env.NODE_ENV !== "production") return null;

  const origin = request.headers.get("origin");
  if (!origin) {
    return Response.json({ error: "Origem da requisicao ausente." }, { status: 403 });
  }

  if (request.headers.get("sec-fetch-site") === "cross-site") {
    return Response.json({ error: "Origem da requisicao nao autorizada." }, { status: 403 });
  }

  const allowed = new Set([new URL(request.url).origin, ...configuredOrigins()]);
  const proxyOrigin = forwardedOrigin(request);
  if (proxyOrigin) allowed.add(proxyOrigin);
  if (!allowed.has(origin)) {
    return Response.json({ error: "Origem da requisicao nao autorizada." }, { status: 403 });
  }

  return null;
}
