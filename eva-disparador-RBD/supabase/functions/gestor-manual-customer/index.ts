import { gestorServe } from "../_shared/gestor/serve.ts";
import { authenticatedClient } from "../_shared/gestor/supabase.ts";
import { createManualCustomerHandler } from "./handler.ts";

// Regras em handler.ts (CPF com resumo protegido e cópia cifrada, frente L17).
gestorServe(
  createManualCustomerHandler({
    env: Deno.env,
    async createFamily(request, payload) {
      const client = authenticatedClient(request);
      const { data, error } = await client.rpc("create_manual_customer_family", {
        input_payload: payload,
      });
      if (error) throw error;
      return data as Record<string, unknown>;
    },
  }),
);
