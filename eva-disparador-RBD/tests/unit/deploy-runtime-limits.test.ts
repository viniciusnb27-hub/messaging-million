import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const deploy = readFileSync(resolve(process.cwd(), "scripts/deploy-production-vps.sh"), "utf8");
const block = (role: string) => {
  const end = deploy.indexOf(`--label com.yatta.eva.role=${role} `);
  expect(end, `docker run for ${role}`).toBeGreaterThan(0);
  return deploy.slice(deploy.lastIndexOf("docker run -d", end), end);
};

describe("production runtime limits", () => {
  it("compresses responses at the stable proxy", () => {
    const proxy = deploy.slice(deploy.indexOf("render_proxy_config() {"));
    expect(proxy.slice(0, proxy.indexOf("reverse_proxy"))).toContain("encode zstd gzip");
  });

  it("bounds memory (generous, overridable), CPU and log size of the web container", () => {
    const web = block("web");
    for (const flag of [
      `--memory "$web_memory"`,
      `--cpus "$web_cpus"`,
      "--pids-limit 4096",
      "--log-opt max-size=50m",
      "--log-opt max-file=5",
    ])
      expect(web).toContain(flag);
  });

  it("bounds memory (generous, overridable), CPU and log size of the scheduler container", () => {
    const scheduler = block("scheduler");
    for (const flag of [
      `--memory "$scheduler_memory"`,
      `--cpus "$scheduler_cpus"`,
      "--log-opt max-size=20m",
      "--log-opt max-file=5",
    ])
      expect(scheduler).toContain(flag);
  });
});
