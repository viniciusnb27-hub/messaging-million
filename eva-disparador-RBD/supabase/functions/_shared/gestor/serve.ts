import { jsonResponse } from "./http.ts";

// Trava única das Edge Functions gestor-*: nascem desligadas no banco da EVA.
// Só atendem com GESTOR_EDGE_FUNCTIONS_ENABLED=true, ligado pelo dono na liberação do GestorFlow.
export const GESTOR_EDGE_FUNCTIONS_ENV = "GESTOR_EDGE_FUNCTIONS_ENABLED";

type Handler = (request: Request) => Response | Promise<Response>;

export function gestorEdgeEnabled(env: Pick<typeof Deno.env, "get"> = Deno.env): boolean {
  return env.get(GESTOR_EDGE_FUNCTIONS_ENV)?.trim().toLowerCase() === "true";
}

export function gestorGuard(
  handler: Handler,
  env: Pick<typeof Deno.env, "get"> = Deno.env,
): Handler {
  return (request) =>
    gestorEdgeEnabled(env)
      ? handler(request)
      : jsonResponse(
          { error: { code: "GESTOR_DISABLED", message: "GestorFlow ainda não está liberado." } },
          503,
        );
}

export function gestorServe(handler: Handler): void {
  Deno.serve(gestorGuard(handler));
}
