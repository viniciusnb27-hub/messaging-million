import { serviceClient } from "../_shared/supabase.ts";
import { createPublicOnboardingHandler, type SubmitResult } from "./handler.ts";

// Autocadastro público (verify_jwt = false). Empresa pelo domínio, módulo
// public_onboarding, limite por IP/telefone e consentimento: regras em
// handler.ts e na função public.public_onboarding_submit (L8).
let client: ReturnType<typeof serviceClient> | null = null;
const currentClient = () => (client ??= serviceClient());

Deno.serve(
  createPublicOnboardingHandler({
    env: Deno.env,
    async submit(input) {
      const { data, error } = await currentClient().rpc("public_onboarding_submit", { input });
      if (error) throw new Error("public_onboarding_submit_failed");
      return data as SubmitResult;
    },
  }),
);
