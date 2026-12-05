import { createFileRoute } from "@tanstack/react-router";
import type {} from "@tanstack/react-start";
import { buildInfraControlSnapshot } from "@/lib/eva/infrastructure/adapters";
import { INFRA_DEMO_NODES } from "@/lib/eva/infrastructure/fixtures";

/**
 * Read-only server boundary for the infrastructure control surface.
 *
 * This endpoint deliberately serves the explicit local/demo source only. It
 * never accepts a host, URL, credential, command or probe request from the
 * browser, and therefore cannot turn a dashboard read into an SSH/network
 * side effect or an implicit production health claim.
 */
export const Route = createFileRoute("/api/infrastructure/")({
  server: {
    handlers: {
      GET: ({ request }) => {
        const url = new URL(request.url);
        if ([...url.searchParams.keys()].length > 0) {
          return Response.json(
            { error: "infrastructure_query_not_supported" },
            { status: 400, headers: { "cache-control": "no-store" } },
          );
        }

        const snapshot = buildInfraControlSnapshot({
          observations: INFRA_DEMO_NODES,
          source: "LOCAL_DEMO",
        });
        return Response.json(snapshot, {
          status: 200,
          headers: {
            "cache-control": "no-store",
            "x-eva-infrastructure-source": "LOCAL_DEMO",
          },
        });
      },
    },
  },
});
