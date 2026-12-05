import { test as base, expect, type APIRequestContext } from "@playwright/test";
import { createE2ENetworkPolicy } from "../../scripts/e2e-network-policy.mjs";

const policy = createE2ENetworkPolicy(
  Number(new URL(process.env.EVA_E2E_APP_ORIGIN ?? "http://127.0.0.1:3101").port || "80"),
);

/**
 * Default-deny browser network policy for the E2E suite. Individual journey
 * fixtures may fulfill synthetic routes, but the only origins that can reach
 * the network are this run's app server and the synthetic Supabase endpoint.
 */
export const test = base.extend({
  request: async ({ playwright, baseURL }, provide) => {
    if (!baseURL) throw new Error("Playwright baseURL is required by the network guard.");
    const requestContext = await playwright.request.newContext({ baseURL });
    const guardedRequest = new Proxy(requestContext, {
      get(target, property, receiver) {
        const value = Reflect.get(target, property, receiver) as unknown;
        if (
          typeof value !== "function" ||
          !["fetch", "get", "head", "post", "put", "patch", "delete"].includes(String(property))
        )
          return typeof value === "function" ? value.bind(target) : value;
        return (...args: unknown[]) => {
          const input = args[0];
          const url = new URL(String(input), baseURL).href;
          if (!policy.permits(url)) throw new Error(`E2E_NETWORK_DESTINATION_BLOCKED: ${url}`);
          return (value as (...methodArgs: unknown[]) => unknown).apply(target, args);
        };
      },
    }) as APIRequestContext;
    await provide(guardedRequest);
    await requestContext.dispose();
  },
  context: async ({ context, baseURL }, provide) => {
    if (!baseURL) throw new Error("Playwright baseURL is required by the network guard.");
    await context.route("**/*", async (route) => {
      if (policy.permits(route.request().url())) {
        await route.continue();
      } else {
        await route.abort("blockedbyclient");
      }
    });
    // These journeys do not use realtime sockets. Close every WebSocket so
    // browser traffic cannot bypass the HTTP route allowlist.
    await context.routeWebSocket("**/*", (socket) => socket.close());
    await provide(context);
  },
});

export { expect };
export type { Page, Route } from "@playwright/test";
