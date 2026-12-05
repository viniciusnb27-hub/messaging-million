import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import {
  assertE2ENetworkDestination,
  createE2ENetworkPolicy,
} from "../../scripts/e2e-network-policy.mjs";

describe("E2E network destination policy", () => {
  const policy = createE2ENetworkPolicy(3101);

  it.each(["http://127.0.0.1:3101/healthz", "http://127.0.0.1:54331/auth/v1/health"])(
    "allows synthetic loopback destination %s",
    (url) => {
      expect(policy.permits(url)).toBe(true);
      expect(() => assertE2ENetworkDestination(url, policy)).not.toThrow();
    },
  );

  it.each([
    "http://127.0.0.1:54321/rest/v1/",
    "http://127.0.0.1:54332/rest/v1/",
    "http://127.0.0.1:3102/",
    "https://127.0.0.1:54331/",
    "https://cuzhggjtfamlhdvbzafj.supabase.co/rest/v1/",
    "https://app.mobimedical.com.br/cliente/saude",
    "http://localhost:3101/",
    "http://127.0.0.1.evil.test:3101/",
    "not a URL",
  ])("rejects non-allowlisted destination %s", (url) => {
    expect(policy.permits(url)).toBe(false);
    expect(() => assertE2ENetworkDestination(url, policy)).toThrow(
      /E2E_NETWORK_DESTINATION_BLOCKED/,
    );
  });

  it("requires a valid app port", () => {
    expect(() => createE2ENetworkPolicy(0)).toThrow("E2E_APP_PORT_INVALID");
    expect(() => createE2ENetworkPolicy(65_536)).toThrow("E2E_APP_PORT_INVALID");
    expect(() => createE2ENetworkPolicy(54321)).toThrow("E2E_APP_PORT_INVALID");
    expect(() => createE2ENetworkPolicy(54331)).toThrow("E2E_APP_PORT_INVALID");
    expect(() => createE2ENetworkPolicy(54332)).toThrow("E2E_APP_PORT_INVALID");
  });

  it("statically keeps build, webServer, and runner inside the default-deny namespace", () => {
    const packageJson = JSON.parse(readFileSync("package.json", "utf8")) as {
      scripts: Record<string, string>;
    };
    const wrapper = readFileSync("scripts/run-e2e-isolated.mjs", "utf8");
    const config = readFileSync("playwright.config.ts", "utf8");

    expect(packageJson.scripts["test:e2e"]).toBe("node scripts/run-e2e-isolated.mjs");
    expect(wrapper).toContain('["--net", "--", "sh", "-c"');
    expect(wrapper).toContain('exec "$@"');
    expect(wrapper).toMatch(/executable,\s*"exec",\s*"playwright",\s*"test"/);
    expect(wrapper).toContain("iptables -w -P OUTPUT DROP");
    expect(wrapper).toContain("ip6tables -w -P OUTPUT DROP");
    expect(wrapper).toContain('PLAYWRIGHT_E2E_BUILD: "1"');
    expect(config).toContain("E2E_NETWORK_NAMESPACE_REQUIRED");
    expect(config).toContain('SUPABASE_URL: "http://127.0.0.1:54331"');
  });
});
