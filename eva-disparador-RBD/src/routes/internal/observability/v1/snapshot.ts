import { timingSafeEqual } from "node:crypto";
import { createFileRoute } from "@tanstack/react-router";
import type {} from "@tanstack/react-start";

function authorized(request: Request) {
  const expected = process.env.FRUTO_OBSERVABILITY_KEY?.trim();
  const provided = request.headers.get("x-fruto-observability-key")?.trim();
  if (!expected || !provided) return false;
  const a = Buffer.from(expected);
  const b = Buffer.from(provided);
  return a.length === b.length && timingSafeEqual(a, b);
}

export const Route = createFileRoute("/internal/observability/v1/snapshot")({
  server: {
    handlers: {
      GET: ({ request }) => {
        if (!authorized(request)) {
          return Response.json(
            { error: "unauthorized" },
            { status: 401, headers: { "cache-control": "no-store" } },
          );
        }
        return Response.json(
          {
            status: "healthy",
            version: process.env.GIT_SHA?.slice(0, 64) ?? null,
            metrics: { source: "crm-eva", mode: "read_only", eventsAvailable: false },
          },
          { headers: { "cache-control": "no-store" } },
        );
      },
    },
  },
});
