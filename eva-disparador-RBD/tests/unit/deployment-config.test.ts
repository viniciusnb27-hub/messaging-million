import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { load } from "js-yaml";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("VPS deployment configuration", () => {
  it("keeps independent blue/green services without blocking Caddy startup", async () => {
    const compose = await readProjectFile("docker-compose.yml");

    expect(compose).toContain("eva-staging-blue:");
    expect(compose).toContain("eva-staging-green:");
    expect(compose).toContain("eva-production-blue:");
    expect(compose).toContain("eva-production-green:");
    expect(compose).not.toContain("depends_on:");
  });

  it("routes through a reloadable Caddy fragment instead of a fixed application container", async () => {
    const caddyfile = await readProjectFile("deploy/Caddyfile");
    const compose = await readProjectFile("docker-compose.yml");

    expect(caddyfile).toContain("import /etc/caddy/routes.caddy");
    expect(compose).toContain("EVA_CADDY_ROUTES_FILE:-/opt/eva/caddy/routes.caddy");
    expect(compose).toContain(":/etc/caddy/routes.caddy:ro");
  });

  it("builds the inactive color, validates health, and reloads Caddy before activation", async () => {
    const deployScript = await readProjectFile("scripts/deploy-vps.sh");

    expect(deployScript).toContain("inactive_color");
    expect(deployScript).toContain("docker build");
    expect(deployScript).toContain("State.Health.Status");
    expect(deployScript).toContain("caddy reload");
  });

  it("checks out the immutable GitHub revision on the remote host", async () => {
    const workflow = await readProjectFile(".github/workflows/ci.yml");

    expect(workflow).toContain("git checkout --detach '${{ github.sha }}'");
    expect(workflow).not.toContain('checkout --detach "${GITHUB_SHA}"');
  });

  it("loads the deploy key through ssh-agent so CI can use a passphrase-protected key", async () => {
    const workflow = await readProjectFile(".github/workflows/ci.yml");

    expect(workflow).toContain("VPS_DEPLOY_KEY_PASSPHRASE");
    expect(workflow).toContain("ssh-add");
    expect(workflow).toContain("SSH_ASKPASS_REQUIRE=force");
  });

  it("fetches history for Gitleaks so first pushes can scan a valid commit range", async () => {
    const workflow = await readProjectFile(".github/workflows/ci.yml");

    expect(workflow).toContain("fetch-depth: 0");
  });

  it("uses readiness for web containers and command-based scheduler healthchecks", async () => {
    const compose = await readProjectFile("docker-compose.yml");
    const vpsCompose = await readProjectFile("docker-compose.vps.yml");
    const dockerfile = await readProjectFile("Dockerfile");
    const schedulerDeploy = await readProjectFile("scripts/deploy-scheduler-vps.sh");

    for (const file of [compose, vpsCompose, dockerfile]) {
      expect(file).toContain("/readyz");
    }

    expect(compose).toContain('/app/scripts/eva-scheduler.mjs",');
    expect(compose).toContain('"healthcheck"');
    expect(vpsCompose).toContain('/app/scripts/eva-scheduler.mjs",');
    expect(vpsCompose).toContain('"healthcheck"');
    expect(schedulerDeploy).toContain(
      '--health-cmd "node /app/scripts/eva-scheduler.mjs healthcheck"',
    );
    expect(schedulerDeploy).toContain('disconnect_from_network "$candidate_name"');
    expect(schedulerDeploy).toContain('rename_with_retry "$candidate_name" "$container_name"');
    expect(schedulerDeploy).toContain('docker stop "$legacy_container_name"');
  });

  it("keeps production containers private and switches the Traefik network alias after readiness", async () => {
    const deployScript = await readProjectFile("scripts/deploy-vps-traefik.sh");

    expect(deployScript).toContain("/readyz");
    expect(deployScript).toContain('docker network connect --alias "$stable_alias"');
    expect(deployScript).toContain("wait_for_proxy");
    expect(deployScript).toContain("sleep 2");
    expect(deployScript).not.toContain("--publish");
    expect(deployScript).toContain("--read-only");
    expect(deployScript).toContain("no-new-privileges:true");
  });

  it("installs EVA gateway headers, request limits, and route-specific rate limits", async () => {
    const middleware = await readProjectFile("deploy/traefik-eva-security.yml");
    const installer = await readProjectFile("scripts/install-traefik-eva-security.sh");

    expect(middleware).toContain("Content-Security-Policy");
    expect(middleware).toContain("maxRequestBodyBytes: 1048576");
    expect(middleware).toContain("eva-auth-rate-limit:");
    expect(installer).toContain('"yatta-crm-https"');
    expect(installer).not.toContain('"yatta-crm-bridge-https"');
    expect(installer).toContain("bak-eva-security");
  });

  it("monitors VPS disk usage at the operational warning and critical thresholds", async () => {
    const monitor = await readProjectFile("scripts/eva-disk-monitor.sh");
    const installer = await readProjectFile("scripts/install-eva-disk-monitor.sh");
    const timer = await readProjectFile("deploy/systemd/eva-disk-monitor.timer");

    expect(monitor).toContain("EVA_DISK_WARNING_PERCENT:-75");
    expect(monitor).toContain("EVA_DISK_CRITICAL_PERCENT:-85");
    expect(monitor).toContain("eva-disk-monitor");
    expect(installer).toContain("systemctl enable --now eva-disk-monitor.timer");
    expect(timer).toContain("OnUnitActiveSec=5min");
  });
});

describe("deploy-production workflow_dispatch", () => {
  it("stays within the GitHub limit of 25 inputs", async () => {
    const workflow = load(await readProjectFile(".github/workflows/deploy-production.yml")) as {
      on: { workflow_dispatch: { inputs: Record<string, unknown> } };
    };
    const inputs = Object.keys(workflow.on.workflow_dispatch.inputs);

    expect(inputs.length).toBeLessThanOrEqual(25);
    expect(inputs).not.toContain("enable_patient_mobile_auth");
  });
});
