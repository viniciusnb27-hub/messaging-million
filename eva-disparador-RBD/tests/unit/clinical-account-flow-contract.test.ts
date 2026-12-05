import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("clinical account flow contract", () => {
  it("[HIGH_RISK:clinic_existing_adapter_reused_or_replacement_reasoned] reuses the existing provider adapter after the agent captures the CPF", async () => {
    const source = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(source).toContain("const shouldCreateClinicAccount = requestedClinicAccount;");
    expect(source).toContain("const wantsTestAccount = requestedTestAccount;");
    expect(source).toMatch(
      /await mobmedical\.loginPatient\(\s*\{ cpf: normalized\.cpf \},\s*clinicApiOverride,?\s*\)/,
    );
    expect(source).toContain("await mobmedical.loginPatient({ cpf }, clinicApiOverride)");
  });

  it("uses CPF as an identifier without presenting it as a password", async () => {
    const source = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(source).not.toContain("Senha (CPF)");
    expect(source).not.toContain("senha: cpf");
    expect(source).toContain('auditContent: "[Link temporário de acesso à clínica enviado]"');
  });
});
