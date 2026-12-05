import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { afterEach, describe, expect, it } from "vitest";

const require = createRequire(import.meta.url);
const tsxLoader = pathToFileURL(require.resolve("tsx/esm")).href;
const cliPath = fileURLToPath(new URL("../src/cli.ts", import.meta.url));

// Dados fictícios: CPF de teste válido e contatos inventados.
const CPF = "52998224725";
const PHONE = "41987654321";
const EMAIL = "maria.ficticia@example.com";

const temporaryDirectories: string[] = [];

function runCli(args: string[], extraEnv: Record<string, string> = {}) {
  const cwd = mkdtempSync(path.join(os.tmpdir(), "importer-cli-"));
  temporaryDirectories.push(cwd);
  const csvFile = path.join(cwd, "clientes.csv");
  writeFileSync(
    csvFile,
    `external_id,full_name,cpf,email,phone\nC1,Maria Ficticia,${CPF},${EMAIL},${PHONE}\nC2,Joao Inventado,123,joao.invalido,${PHONE}\n`,
  );
  const env: NodeJS.ProcessEnv = { ...process.env, ...extraEnv };
  delete env.SUPABASE_URL;
  delete env.SUPABASE_SERVICE_ROLE_KEY;
  if (!("IMPORT_OPERATOR_PROFILE_ID" in extraEnv)) delete env.IMPORT_OPERATOR_PROFILE_ID;
  const output = spawnSync(
    process.execPath,
    ["--import", tsxLoader, cliPath, ...args, "--file", csvFile, "--type", "customers"],
    { cwd, env, encoding: "utf8", timeout: 60_000 },
  );
  return { cwd, output };
}

afterEach(() => {
  for (const directory of temporaryDirectories.splice(0)) {
    rmSync(directory, { recursive: true, force: true });
  }
});

describe("importer cli", () => {
  it("validate writes a local report without personal data", () => {
    const { cwd, output } = runCli(["validate"]);
    expect(output.status).toBe(1);
    const reportDirectory = path.join(cwd, ".yatta", "imports");
    const [reportName] = readdirSync(reportDirectory);
    expect(reportName).toMatch(/^luto-cruzeiro-customers-[0-9a-f]{12}\.json$/);
    const report = readFileSync(path.join(reportDirectory, reportName ?? ""), "utf8");
    const parsed = JSON.parse(report) as { counts: Record<string, number> };
    expect(parsed.counts.totalRows).toBe(2);
    expect(parsed.counts.validRows).toBe(1);
    expect(parsed.counts.invalidRows).toBe(1);
    for (const value of [CPF, PHONE, EMAIL, "Maria Ficticia", "Joao Inventado", "joao.invalido"]) {
      expect(report).not.toContain(value);
      expect(output.stdout).not.toContain(value);
    }
  }, 60_000);

  it("apply refuses to run without the operator profile id", () => {
    const { cwd, output } = runCli(["apply"]);
    expect(output.status).not.toBe(0);
    expect(output.stderr).toContain("--operator");
    expect(readdirSync(cwd)).toEqual(["clientes.csv"]);
  }, 60_000);
});
