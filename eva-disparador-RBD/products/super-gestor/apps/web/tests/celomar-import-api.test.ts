import { beforeEach, describe, expect, it, vi } from "vitest";

const invoke = vi.fn();

vi.mock("../src/lib/env", () => ({
  env: { useMocks: false, supabaseUrl: "http://127.0.0.1:54321", supabaseAnonKey: "local" },
}));
vi.mock("../src/lib/supabase", () => ({ supabase: { functions: { invoke } } }));

const { importCelomarAgreements, filesFingerprint } =
  await import("../src/components/imports/celomar/api");
const { runCelomarDryRun } = await import("../src/components/imports/celomar/validate");
const { celomarTemplates } = await import("../src/components/imports/celomar/templates");

type Body = Record<string, unknown> & { action: string };

describe("importCelomarAgreements", () => {
  beforeEach(() => {
    invoke.mockReset();
  });

  it("abre o lote, grava um contrato por chamada e fecha o lote", async () => {
    const files = { ...celomarTemplates };
    const report = runCelomarDryRun(files, { today: "2026-10-17" });
    invoke.mockImplementation(async (_name: string, options: { body: Body }) => {
      const { body } = options;
      if (body.action === "start")
        return { data: { result: { importJobId: "job-1" } }, error: null };
      if (body.action === "finish")
        return { data: { result: { status: "COMPLETED" } }, error: null };
      const bundle = body.bundle as { number: string };
      if (bundle.number === "VDA-0002") {
        return { data: { result: { status: "ALREADY_IMPORTED" } }, error: null };
      }
      if (bundle.number === "LOC-0002") {
        return { data: null, error: new Error("Veículo VEI-004 não está disponível no sistema.") };
      }
      return { data: { result: { status: "IMPORTED", agreementStatus: "OVERDUE" } }, error: null };
    });

    const progress: number[] = [];
    const outcome = await importCelomarAgreements({
      tenantSlug: "celomar",
      files,
      report,
      onProgress: (item) => progress.push(item.done),
    });

    expect(outcome.importJobId).toBe("job-1");
    expect(outcome.results.map((item) => [item.number, item.status])).toEqual([
      ["VDA-0001", "IMPORTED"],
      ["VDA-0002", "ALREADY_IMPORTED"],
      ["LOC-0001", "IMPORTED"],
      ["LOC-0002", "FAILED"],
    ]);
    expect(outcome.results[3]?.message).toMatch(/não está disponível/);
    expect(progress).toEqual([0, 1, 2, 3, 4]);

    const calls = invoke.mock.calls.map((call) => {
      const [name, options] = call as [string, { body: Body }];
      return [name, options.body.action] as const;
    });
    expect(calls).toEqual([
      ["gestor-celomar-import", "start"],
      ["gestor-celomar-import", "import-agreement"],
      ["gestor-celomar-import", "import-agreement"],
      ["gestor-celomar-import", "import-agreement"],
      ["gestor-celomar-import", "import-agreement"],
      ["gestor-celomar-import", "record-failure"],
      ["gestor-celomar-import", "finish"],
    ]);
    const start = (invoke.mock.calls[0] as [string, { body: Body }])[1].body;
    expect(start).toMatchObject({
      tenantSlug: "celomar",
      fileSha256: await filesFingerprint(files),
      totalRows: 4,
      validRows: 4,
      invalidRows: 0,
    });
    const first = (invoke.mock.calls[1] as [string, { body: Body }])[1].body;
    expect(first).toMatchObject({ importJobId: "job-1", rowNumber: 1 });
    expect((first.bundle as { installments: unknown[] }).installments).toHaveLength(12);
  });

  it("gera a mesma impressão digital para os mesmos arquivos", async () => {
    const files = { ...celomarTemplates };
    expect(await filesFingerprint(files)).toMatch(/^[0-9a-f]{64}$/);
    expect(await filesFingerprint(files)).toBe(await filesFingerprint({ ...celomarTemplates }));
    expect(await filesFingerprint({ ...files, parcelas: "" })).not.toBe(
      await filesFingerprint(files),
    );
  });
});
