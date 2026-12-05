import { afterEach, describe as vitestDescribe, expect, it } from "vitest";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { skipWithoutPosix } from "../host-capabilities";

const describe = vitestDescribe.skipIf(skipWithoutPosix());

const root = resolve(process.cwd());
const helper = join(root, "scripts/attest-tenant-legal-identity-owner.sh");
const workflow = join(root, ".github/workflows/attest-eva-legal-identity.yml");
const dirs: string[] = [];

afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function runHelper(
  previous: unknown[],
  ready = true,
  sha = "0123456789abcdef0123456789abcdef01234567",
) {
  const dir = mkdtempSync(join(tmpdir(), "eva-legal-attestation-"));
  dirs.push(dir);
  const capture = join(dir, "payload.json");
  const curl = join(dir, "curl");
  writeFileSync(
    curl,
    `#!${process.execPath}
const fs = require("node:fs");
const args = process.argv.slice(2); const url = args.at(-1);
const out = args[args.indexOf("-o") + 1];
if (url === "https://readyz.mock/readyz") {
  fs.writeFileSync(out, process.env.MOCK_READY === "true" ? '{"status":"ok","checks":{"config":{"status":"ok"},"supabase":{"status":"ok"}}}' : '{"status":"fail"}');
  process.stdout.write("HTTP/1.1 200 OK\\r\\nx-eva-release: ${sha}\\r\\n\\r\\n"); process.exit(0);
}
if (url.includes("/rpc/eva_finance_owner_attestation_context")) {
  process.stdout.write('{"actorUserId":"owner-uuid","currentIdentityHash":"currenthash"}'); process.exit(0);
}
if (url.includes("/eva_commands?")) { process.stdout.write(process.env.MOCK_PREVIOUS); process.exit(0); }
if (url.includes("/rpc/eva_finance_attest_tenant_legal_identity")) {
  fs.writeFileSync(process.env.MOCK_CAPTURE, args[args.indexOf("--data") + 1]);
  process.stdout.write('{"commandId":"command-uuid","source":"OWNER_ATTESTATION","externalReceipt":false,"externalEffects":false,"chargeCreated":false,"benefitCreated":false}'); process.exit(0);
}
process.exit(99);
`,
  );
  chmodSync(curl, 0o755);
  const result = spawnSync(helper, {
    cwd: root,
    encoding: "utf8",
    env: {
      ...process.env,
      PATH: `${dir}:${process.env.PATH}`,
      MOCK_CAPTURE: capture,
      MOCK_PREVIOUS: JSON.stringify(previous),
      MOCK_READY: String(ready),
      SUPABASE_URL: "https://mock.supabase.test",
      SERVICE_ROLE_KEY: "mock-service-key",
      EVA_EMPRESA_ID: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
      EVA_READYZ_URL: "https://readyz.mock/readyz",
      EVA_RELEASE_SHA: sha,
      EVA_LEGAL_IDENTITY_OWNER_ATTEST_CONFIRM: "YES",
      EVA_LEGAL_IDENTITY_REASON: "Owner attests legal identity for helper regression proof",
      EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY: "owner-attestation:key/with reserved chars",
    },
  });
  return { result, capture };
}

describe("legal identity owner-attestation helper", () => {
  it("uses the current hash for a first execution with no prior command", () => {
    const { result, capture } = runHelper([]);
    expect(result.status).toBe(0);
    expect(JSON.parse(readFileSync(capture, "utf8")).p_expected_current_hash).toBe("currenthash");
  });

  it("reuses the original command hash on an exact replay", () => {
    const { result, capture } = runHelper([
      { payload: { source: "OWNER_ATTESTATION", expectedCurrentHash: "beforehash" } },
    ]);
    expect(result.status).toBe(0);
    expect(JSON.parse(readFileSync(capture, "utf8")).p_expected_current_hash).toBe("beforehash");
  });

  it("fails closed for a malformed release SHA and an unhealthy readyz body", () => {
    expect(runHelper([], true, "not-a-sha").result.status).toBe(64);
    expect(runHelper([], false).result.status).not.toBe(0);
  });

  it("keeps the GitHub confirmation handoff and strict service-role source", () => {
    const source = readFileSync(workflow, "utf8");
    expect(source).toContain(
      'test "$EVA_LEGAL_IDENTITY_OWNER_ATTEST_CONFIRM" = "ATTEST_MOBIMEDICAL_OWNER_LEGAL_IDENTITY"',
    );
    expect(source).toContain("EVA_LEGAL_IDENTITY_OWNER_ATTEST_CONFIRM=YES");
    expect(source).toContain("SUPABASE_SERVICE_ROLE_KEY");
    expect(source).not.toContain("SUPABASE_SECRET_KEY");
    expect(source).toContain("version: 2.111.0");
  });
});
