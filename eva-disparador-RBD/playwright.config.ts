import { defineConfig, devices } from "@playwright/test";
import { createServer } from "node:net";
import { createE2ENetworkPolicy } from "./scripts/e2e-network-policy.mjs";

const requestedPort = Number.parseInt(process.env.EVA_E2E_PORT ?? "3101", 10);

if (!Number.isSafeInteger(requestedPort) || requestedPort < 0 || requestedPort > 65_535) {
  throw new Error("EVA_E2E_PORT must be 0 or a valid TCP port.");
}

async function getE2EPort() {
  if (requestedPort !== 0) return requestedPort;

  const reservation = createServer();
  await new Promise<void>((resolve, reject) => {
    reservation.once("error", reject);
    reservation.listen(0, "127.0.0.1", () => resolve());
  });
  const address = reservation.address();
  if (!address || typeof address === "string") {
    reservation.close();
    throw new Error("Unable to reserve an ephemeral loopback port for Playwright.");
  }
  const port = address.port;
  await new Promise<void>((resolve, reject) =>
    reservation.close((error) => (error ? reject(error) : resolve())),
  );
  return port;
}

const e2ePort = await getE2EPort();
// Keep fixtures and the webServer on the same dynamically selected port.
process.env.EVA_E2E_PORT = String(e2ePort);
const e2eBaseUrl = `http://127.0.0.1:${e2ePort}`;

if (process.env.EVA_E2E_NETWORK_ISOLATED !== "1") {
  throw new Error("E2E_NETWORK_NAMESPACE_REQUIRED: use pnpm test:e2e");
}
const e2eNetworkPolicy = createE2ENetworkPolicy(e2ePort);
process.env.EVA_E2E_APP_ORIGIN = e2eNetworkPolicy.appOrigin;
process.env.EVA_E2E_SUPABASE_ORIGIN = e2eNetworkPolicy.supabaseOrigin;

export default defineConfig({
  testDir: "./tests/e2e",
  fullyParallel: true,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 2 : 0,
  reporter: process.env.CI ? "github" : "list",
  use: {
    baseURL: e2eBaseUrl,
    serviceWorkers: "block",
    trace: "on-first-retry",
  },
  projects: [
    { name: "desktop-chromium", use: { ...devices["Desktop Chrome"] } },
    { name: "mobile-chromium", use: { ...devices["Pixel 7"] } },
  ],
  webServer: {
    command: "node scripts/playwright-webserver.mjs",
    url: `${e2eBaseUrl}/healthz`,
    env: {
      PORT: String(e2ePort),
      HOST: "127.0.0.1",
      NITRO_HOST: "127.0.0.1",
      PLAYWRIGHT_E2E_BUILD: process.env.PLAYWRIGHT_E2E_BUILD ?? "1",
      // Tests compile against a loopback-only public client so they cannot
      // accidentally bootstrap a real Supabase tenant or SSO session.
      SUPABASE_URL: "http://127.0.0.1:54331",
      SUPABASE_PUBLISHABLE_KEY: "sb_publishable_eva_e2e",
      VITE_SUPABASE_URL: "http://127.0.0.1:54331",
      VITE_SUPABASE_PUBLISHABLE_KEY: "sb_publishable_eva_e2e",
      MCP_ENABLED: "false",
      EVA_E2E_APP_ORIGIN: e2eNetworkPolicy.appOrigin,
      EVA_E2E_SUPABASE_ORIGIN: e2eNetworkPolicy.supabaseOrigin,
      EVA_E2E_NETWORK_ISOLATED: "1",
    },
    reuseExistingServer: false,
    timeout: 180_000,
  },
});
