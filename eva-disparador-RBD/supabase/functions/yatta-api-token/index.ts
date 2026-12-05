import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createMemoryRateLimiter } from "../pedidos-order-core/core.ts";
import { createTokenHandler, type IssueResult } from "./core.ts";

// verify_jwt = false: quem chama é o parceiro, autenticado por client_id e client_secret.
// Desligada até EVA_API_TOKEN_ENABLED=true.
const limiter = createMemoryRateLimiter(30, 60_000);

Deno.serve(
  createTokenHandler({
    enabled: Deno.env.get("EVA_API_TOKEN_ENABLED") === "true",
    allow: (key) => limiter(key, Date.now()).allowed,
    log: (event) => console.error(JSON.stringify(event)),
    async issue({ clientId, secretHash, tokenHash, scopes }) {
      const service = createClient(
        Deno.env.get("SUPABASE_URL") ?? "",
        Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
        { auth: { persistSession: false, autoRefreshToken: false } },
      );
      const { data, error } = await service.rpc("eva_api_token_issue", {
        p_client_id: clientId,
        p_secret_hash: secretHash,
        p_token_hash: tokenHash,
        p_scopes: scopes,
      });
      if (error) throw error;
      return data as IssueResult;
    },
  }),
);
