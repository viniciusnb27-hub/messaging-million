/**
 * EVA terminates TLS at the production proxy, so the request reaching the
 * Node server is plain HTTP on an internal host. Rebuild the public origin
 * from X-Forwarded-Host/X-Forwarded-Proto so OAuth resource metadata and
 * WWW-Authenticate challenges advertise the public HTTPS URL.
 */
export function withForwardedHttpsOrigin(request: Request): Request {
  const forwardedProto = request.headers.get("x-forwarded-proto")?.split(",")[0]?.trim();
  if (forwardedProto !== "https") return request;

  const url = new URL(request.url);
  if (url.protocol === "https:") return request;
  url.protocol = "https:";

  return new Request(url, request);
}

export function withForwardedHost(request: Request): Request {
  const forwardedHost = request.headers.get("x-forwarded-host")?.split(",")[0]?.trim();
  if (!forwardedHost) return request;

  const url = new URL(request.url);
  if (url.host === forwardedHost) return request;
  // The URL host setter keeps the old port when the new host has none; the
  // internal Node port must never leak into the public origin.
  url.port = "";
  url.host = forwardedHost;

  return new Request(url, request);
}

export function withPublicOrigin(request: Request): Request {
  return withForwardedHttpsOrigin(withForwardedHost(request));
}
