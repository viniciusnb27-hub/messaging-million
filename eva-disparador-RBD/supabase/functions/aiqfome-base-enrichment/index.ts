import { createAiqfomeBaseEnrichmentHandler } from "../_shared/aiqfome-handlers.ts";
import { createServiceClient } from "../_shared/request-security.ts";

Deno.serve(
  createAiqfomeBaseEnrichmentHandler({
    env: (name) => Deno.env.get(name),
    rpc: async (name, args) => {
      const { data, error } = await createServiceClient().rpc(name, args);
      return { data, error };
    },
  }),
);
