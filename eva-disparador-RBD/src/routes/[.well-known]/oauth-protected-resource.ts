// route: /.well-known/oauth-protected-resource

import { createFileRoute } from "@tanstack/react-router";

import { handleOAuthProtectedResource } from "../../lib/mcp/http";

export const Route = createFileRoute("/.well-known/oauth-protected-resource")({
  server: {
    handlers: {
      ANY: ({ request }) => handleOAuthProtectedResource(request),
    },
  },
});
