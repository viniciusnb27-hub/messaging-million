import { createFileRoute } from "@tanstack/react-router";
import type {} from "@tanstack/react-start";
import { createLeadVaultGatewayResponse as createLeadDataGatewayResponse } from "@/lib/eva/lead-vault/server-gateway";
import {
  createLeadDataRuntime,
  isLeadDataNodeRuntimeEnabled,
} from "@/lib/eva/lead-vault/server-runtime";

/** Same-origin, POST-only boundary. It is deliberately disabled until the server
 * has an approved source mode and provider; the browser never contacts the Node. */
// The generated route tree is refreshed by the TanStack plugin during build.
// Keep this source route independent of a hand-edited generated registry.
export const Route = createFileRoute("/api/lead-data/v1/query")({
  server: {
    handlers: {
      POST: ({ request }) => {
        const sourceMode = process.env.LEAD_DATA_SOURCE_MODE?.trim();
        if (!sourceMode) {
          return Response.json(
            { error: "lead_data_not_enabled" },
            { status: 503, headers: { "cache-control": "no-store" } },
          );
        }
        if (sourceMode !== "NODE_PRIMARY") {
          return Response.json(
            { error: "lead_data_mode_not_implemented" },
            { status: 503, headers: { "cache-control": "no-store" } },
          );
        }
        // Keep an incomplete opt-in inert: do not resolve a session until the
        // private transport is fully configured and explicitly allowlisted.
        if (!isLeadDataNodeRuntimeEnabled()) {
          return Response.json(
            { error: "lead_data_unavailable" },
            { status: 503, headers: { "cache-control": "no-store" } },
          );
        }
        return createLeadDataGatewayResponse(request, {
          sourceMode,
          ...createLeadDataRuntime(),
        });
      },
    },
  },
});
