export const corsHeaders = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers":
    "authorization, x-client-info, apikey, content-type, x-request-id, x-eva-signature, x-paglog-signature, x-signature-provider-signature, x-mobimedical-signature, asaas-access-token",
  "access-control-allow-methods": "GET, POST, OPTIONS",
};

export function jsonResponse(
  body: unknown,
  status = 200,
  headers: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "content-type": "application/json; charset=utf-8",
      ...headers,
    },
  });
}

export function errorResponse(error: unknown, requestId: string, status = 500): Response {
  const message = error instanceof Error ? error.message : "Unexpected error.";
  return jsonResponse(
    {
      error: {
        code: status >= 500 ? "INTERNAL_ERROR" : "REQUEST_ERROR",
        message: status >= 500 ? "Não foi possível processar a solicitação." : message,
        requestId,
      },
    },
    status,
  );
}

export function requestId(request: Request): string {
  return request.headers.get("x-request-id") ?? crypto.randomUUID();
}
