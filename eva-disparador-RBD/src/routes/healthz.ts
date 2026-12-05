import { createFileRoute } from "@tanstack/react-router";
import type {} from "@tanstack/react-start";

export const Route = createFileRoute("/healthz")({
  server: {
    handlers: {
      GET: () =>
        Response.json(
          { status: "ok" },
          {
            headers: {
              "cache-control": "no-store",
            },
          },
        ),
    },
  },
});
