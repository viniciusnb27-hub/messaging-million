import { errorResponse, HttpError } from "../_shared/request-security.ts";

Deno.serve((request) =>
  errorResponse(
    request,
    new HttpError(
      410,
      "function_retired",
      "Esta função foi desativada. Use os diagnósticos autenticados do dispositivo.",
    ),
  ),
);
