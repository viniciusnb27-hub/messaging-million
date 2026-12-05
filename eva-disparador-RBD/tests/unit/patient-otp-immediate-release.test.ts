// @vitest-environment node
import { afterEach, describe as vitestDescribe, expect, it } from "vitest";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { skipWithoutPosix } from "../host-capabilities";

const describe = vitestDescribe.skipIf(skipWithoutPosix());

const manifestPath = "docs/eden/specs/eva-patient-otp-immediate-edge-release-20261004.json";
const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
const functions = ["eva-patient-first-access-otp-worker", "eva-patient-self-registration-start"];
const temporary: string[] = [];
const mutationFlags = [
  "apply_migrations",
  "preview_migrations",
  "deploy_application",
  "runtime_recreate",
  "mutate_runtime_environment",
  "rotate_scheduler_secret",
  "retire_private_llm",
  "configure_clinic_patient_return",
  "activate_aiqfome_catalog_canary",
  "activate_patient_registration",
];

function step(name: string) {
  const body = workflow.split(`      - name: ${name}\n`)[1];
  expect(body).toBeDefined();
  return body.split(/\n {6}- (?:name|uses):/)[0];
}

afterEach(() => {
  for (const directory of temporary.splice(0)) rmSync(directory, { recursive: true, force: true });
});

describe("patient OTP immediate least-privilege release", () => {
  it("selects only worker and start without authorizing deployment or activation", () => {
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(Object.keys(manifest.domains)).toEqual(["patient_otp_immediate_20261004"]);
    expect(manifest.domains.patient_otp_immediate_20261004.edgeFunctions).toEqual(functions);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(step("Select scoped immediate patient OTP manifest")).toContain(
      `BACKEND_MANIFEST=${manifestPath}`,
    );
  });

  it.each(["valid", "deploy_edge_functions", ...mutationFlags])(
    "executes the strict workflow gate for %s",
    (flag) => {
      const guard = step("Require Edge-only scope for immediate patient OTP");
      expect(guard).toContain("if: inputs.edge_manifest == 'patient_otp_immediate_20261004'");
      const values: Record<string, string> = Object.fromEntries(
        mutationFlags.map((name) => [name, "false"]),
      );
      values.deploy_edge_functions = "true";
      if (flag !== "valid") values[flag] = flag === "deploy_edge_functions" ? "false" : "true";
      const script = guard
        .split("        run: |\n")[1]
        .split("\n")
        .map((line) => line.replace(/^ {10}/, ""))
        .join("\n")
        .replace(/\$\{\{ inputs\.([a-z_]+) \}\}/g, (_match, name) => values[name] ?? "");
      const result = spawnSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 });
      expect(result.error).toBeUndefined();
      expect(result.status === 0).toBe(flag === "valid");
    },
  );

  it("requires exact main and completed successful main CI before production mutation", () => {
    const exact = step("Require the exact validated commit");
    expect(exact).toContain('test "$RELEASE_SHA" = "$main_sha"');
    expect(exact).toContain('test "$(git rev-parse HEAD)" = "$main_sha"');
    const certification = step("Require successful main certification for immediate patient OTP");
    expect(certification).toContain("if: inputs.edge_manifest == 'patient_otp_immediate_20261004'");
    expect(certification).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(certification).toContain(
      '.head_sha == $sha and .status == "completed" and .conclusion == "success"',
    );
    expect(
      workflow.indexOf("Require successful main certification for immediate patient OTP"),
    ).toBeLessThan(workflow.indexOf("Deploy exact manifest Edge Functions"));
    expect(workflow.indexOf("Require Edge-only scope for immediate patient OTP")).toBeLessThan(
      workflow.indexOf("Reconcile, preview and apply reviewed pending migrations"),
    );
  });

  it.each([false, true])(
    "runs the real manifest deployer worker-first and stops on worker failure=%s",
    (failWorker) => {
      const directory = mkdtempSync(join(tmpdir(), "eva-otp-manifest-test-"));
      temporary.push(directory);
      const log = join(directory, "calls.log");
      const fakeCli = join(directory, "supabase");
      writeFileSync(
        fakeCli,
        '#!/bin/sh\nprintf "%s\\n" "$*" >> "$SYNTHETIC_LOG"\nif [ "$3" = "$SYNTHETIC_FAIL_FUNCTION" ]; then exit 9; fi\n',
      );
      chmodSync(fakeCli, 0o700);
      const result = spawnSync(
        process.execPath,
        [
          resolve("scripts/deploy-edge-functions-manifest.mjs"),
          "--project-ref",
          "synthetic-project",
          "--manifest",
          resolve(manifestPath),
        ],
        {
          cwd: process.cwd(),
          encoding: "utf8",
          timeout: 10_000,
          env: {
            PATH: `${directory}:${process.env.PATH}`,
            SYNTHETIC_LOG: log,
            SYNTHETIC_FAIL_FUNCTION: failWorker ? functions[0] : "none",
          },
        },
      );
      expect(result.error).toBeUndefined();
      const calls = readFileSync(log, "utf8").trim().split("\n");
      const deployCall = (name: string) =>
        `functions deploy ${name} --project-ref synthetic-project --no-verify-jwt`;
      // A failed Docker bundle is retried once through the Management API (--use-api);
      // when that also fails the deployer stops before the next Function.
      expect(calls).toEqual(
        failWorker
          ? [deployCall(functions[0]), `${deployCall(functions[0])} --use-api`]
          : functions.map(deployCall),
      );
      expect(result.status === 0).toBe(!failWorker);
    },
  );
});
