import { gestorServe } from "../_shared/gestor/serve.ts";
import { jsonResponse } from "../_shared/gestor/http.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import { createPublicOnboardingHandler, type SubmitResult } from "./handler.ts";

// Autocadastro público (verify_jwt = false). Empresa pelo domínio, módulo
// public_onboarding, limite por IP/telefone e consentimento: regras em
// handler.ts e na função gestor.public_onboarding_submit (L8).
let client: ReturnType<typeof serviceClient> | null = null;
const currentClient = () => (client ??= serviceClient());

const handler = createPublicOnboardingHandler({
  env: Deno.env,
  async submit(input) {
    const { data, error } = await currentClient().rpc("public_onboarding_submit", { input });
    if (error) throw new Error("public_onboarding_submit_failed");
    return data as SubmitResult;
  },
});

gestorServe((request) => {
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  // No banco da EVA a entrada pública nasce desligada: só com
  // GESTOR_PUBLIC_ONBOARDING_ENABLED=true o dono liga o autocadastro.
  if (Deno.env.get("GESTOR_PUBLIC_ONBOARDING_ENABLED") !== "true") {
    return jsonResponse({ error: "Public onboarding is disabled." }, 503);
  }
  return handler(request);
});
