import mcp from "./index";
import { withPublicOrigin } from "./forwarded-request";
import { createMcpHttpHandlers } from "./runtime";

const handlers = createMcpHttpHandlers(mcp, {
  resourcePath: "/mcp",
  metadataPath: "/.well-known/oauth-protected-resource",
});

export const handleMcp = (request: Request) => handlers.mcp(withPublicOrigin(request));

export const handleListTools = (request: Request) => handlers.listTools(withPublicOrigin(request));

export const handleInvokeTool = (request: Request, tool: string) =>
  handlers.invokeTool(withPublicOrigin(request), tool);

export const handleOAuthProtectedResource = (request: Request) =>
  handlers.protectedResourceMetadata(withPublicOrigin(request));
