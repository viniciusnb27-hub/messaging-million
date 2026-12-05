import { createAiqfomeCatalogHandler } from "../_shared/aiqfome-handlers.ts";
import { createServiceClient } from "../_shared/request-security.ts";

// Collection belongs to the bounded worker. This endpoint only receives observations.
Deno.serve(
  createAiqfomeCatalogHandler({
    env: (name) => Deno.env.get(name),
    rpc: async (name, args) => {
      const { data, error } = await createServiceClient().rpc(name, args);
      return { data, error };
    },
  }),
);
