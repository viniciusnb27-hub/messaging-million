// route: /mcp

import { createFileRoute } from "@tanstack/react-router";

import { handleMcp } from "../lib/mcp/http";

export const Route = createFileRoute("/mcp")({
  server: {
    handlers: {
      ANY: ({ request }) => handleMcp(request),
    },
  },
});
