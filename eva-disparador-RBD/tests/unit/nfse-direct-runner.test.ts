import { describe, expect, it, vi } from "vitest";
import {
  runNfseDirectTick,
  type NfseDirectDeps,
} from "../../workers/eva-queue/src/nfse-direct-runner";
import { createFakeBrasilNfeProvider } from "../../supabase/functions/_shared/providers/brasilnfe.ts";

const EMP_A = "22222222-2222-4222-8222-222222222222";
const EMP_B = "33333333-3333-4333-8333-333333333333";
const KEY = "1".repeat(50);

const rawJob = (id: string, empresaId: string, extra: Record<string, unknown> = {}) => ({
  invoiceId: id,
  empresaId,
  operation: "EMITIR",
  attempts: 1,
  rpsNumber: 7,
  serieRps: "1",
  ambiente: "HOMOLOGACAO",
  amountCents: 3990,
  competenceDate: "2026-11-01",
  issueDate: "2026-11-02",
  tomador: { document: "52998224725", name: "Maria Teste", email: null },
  provider: "EMISSOR_NACIONAL",
  emitente: {
    cnpj: "11222333000181",
    inscricaoMunicipal: "123",
    municipioIbge: "4106902",
    regime: "SIMPLES_NACIONAL",
  },
  service: {
    description: "Serviços de telemedicina",
    itemListaServico: "040101",
    cnae: "8630504",
    municipioPrestacaoIbge: "4106902",
    aliquotaIssBps: 300,
    regime: "SIMPLES_NACIONAL",
    codigoTributacaoNacional: "040101",
    codigoNbs: "123456789",
  },
  ...extra,
});

type Call = { name: string; args: Record<string, unknown> };

function setup(opts: {
  jobs: unknown[];
  enabled?: boolean;
  loadA1?: NfseDirectDeps["loadA1"];
  runtime?: (empresa: string) => unknown;
}) {
  const calls: Call[] = [];
  const provider = createFakeBrasilNfeProvider();
  const db = {
    rpc: async (name: string, args: Record<string, unknown> = {}) => {
      calls.push({ name, args });
      if (name === "eva_nfse_sweep") return { data: { enqueued: 2 }, error: null };
      if (name === "eva_nfse_claim") return { data: opts.jobs, error: null };
      if (name === "eva_nfse_certificate_runtime") {
        return {
          data: (opts.runtime ?? (() => ({ pfxBase64: "cGZ4", password: "segredo" })))(
            String(args.p_empresa_id),
          ),
          error: null,
        };
      }
      return { data: { ok: true }, error: null };
    },
  };
  const createProvider = vi.fn(() => provider);
  const loadA1 =
    opts.loadA1 ??
    vi.fn(() => ({
      keyPem: "K",
      certPem: "C",
      subject: "EMPRESA LTDA:11222333000181",
      expiresOn: new Date("2027-06-01T00:00:00Z"),
    }));
  const env = (n: string) =>
    n === "EVA_NFSE_DIRECT_ENABLED" && opts.enabled !== false ? "true" : undefined;
  const deps: NfseDirectDeps = {
    db,
    env,
    createProvider,
    loadA1,
    now: () => new Date("2026-11-08T12:00:00Z"),
  };
  return { deps, calls, provider, createProvider, loadA1 };
}

const reports = (calls: Call[]) => calls.filter((c) => c.name === "eva_nfse_report");

describe("runNfseDirectTick", () => {
  it("com a flag env desligada não toca em nada", async () => {
    const { deps, calls } = setup({ jobs: [rawJob("a", EMP_A)], enabled: false });
    const receipt = await runNfseDirectTick(deps);
    expect(receipt.enabled).toBe(false);
    expect(receipt.externalEffects).toBe(false);
    expect(calls).toHaveLength(0);
  });

  it("pede ao claim só o provedor EMISSOR_NACIONAL", async () => {
    const { deps, calls } = setup({ jobs: [] });
    await runNfseDirectTick(deps);
    expect(calls.find((c) => c.name === "eva_nfse_claim")?.args.p_provider).toBe(
      "EMISSOR_NACIONAL",
    );
  });

  it("agrupa por empresa: 1 certificado, 1 report de certificado e 1 provedor por empresa", async () => {
    const { deps, calls, createProvider, loadA1, provider } = setup({
      jobs: [rawJob("a", EMP_A), rawJob("b", EMP_A), rawJob("c", EMP_B)],
    });
    const receipt = await runNfseDirectTick(deps);
    expect(receipt.claimed).toBe(3);
    expect(receipt.issued).toBe(3);
    expect(receipt.externalEffects).toBe(true);
    expect(calls.filter((c) => c.name === "eva_nfse_certificate_runtime")).toHaveLength(2);
    expect(loadA1).toHaveBeenCalledTimes(2);
    expect(calls.filter((c) => c.name === "eva_nfse_certificate_report")).toHaveLength(2);
    expect(createProvider).toHaveBeenCalledTimes(2);
    expect(provider.emitted).toHaveLength(3);
    expect(reports(calls).map((c) => c.args.p_outcome)).toEqual(["ISSUED", "ISSUED", "ISSUED"]);
  });

  it("certificado inválido vira FAILED certificado_invalido sem chamar a Receita", async () => {
    const { deps, calls, provider, createProvider } = setup({
      jobs: [rawJob("a", EMP_A), rawJob("b", EMP_A)],
      loadA1: () => {
        throw new Error("senha errada");
      },
    });
    const receipt = await runNfseDirectTick(deps);
    expect(receipt.failed).toBe(2);
    expect(receipt.externalEffects).toBe(false);
    expect(createProvider).not.toHaveBeenCalled();
    expect(provider.emitted).toHaveLength(0);
    for (const r of reports(calls)) {
      expect(r.args.p_outcome).toBe("FAILED");
      expect((r.args.p_data as Record<string, unknown>).reasonCode).toBe("certificado_invalido");
    }
    expect(JSON.stringify(calls)).not.toContain("segredo");
  });

  it("certificado inválido: só EMITIR vira FAILED; CONSULTAR vira RETRY; CANCELAR fica pendente", async () => {
    const { deps, calls } = setup({
      jobs: [
        rawJob("a", EMP_A),
        rawJob("b", EMP_A, { operation: "CONSULTAR" }),
        rawJob("c", EMP_A, { operation: "CANCELAR", accessKey: KEY }),
      ],
      loadA1: () => {
        throw new Error("senha errada");
      },
    });
    const receipt = await runNfseDirectTick(deps);
    expect(receipt.failed).toBe(1);
    expect(receipt.externalEffects).toBe(false);
    expect(reports(calls).map((c) => c.args.p_outcome)).toEqual([
      "FAILED",
      "RETRY",
      "CANCEL_PENDING",
    ]);
  });

  it("certificado vencido vira FAILED certificado_expirado, mas a validade é reportada", async () => {
    const { deps, calls, createProvider } = setup({
      jobs: [rawJob("a", EMP_A)],
      loadA1: () => ({
        keyPem: "K",
        certPem: "C",
        subject: "EMPRESA",
        expiresOn: new Date("2026-11-01T00:00:00Z"),
      }),
    });
    const receipt = await runNfseDirectTick(deps);
    expect(receipt.failed).toBe(1);
    expect(createProvider).not.toHaveBeenCalled();
    expect((reports(calls)[0].args.p_data as Record<string, unknown>).reasonCode).toBe(
      "certificado_expirado",
    );
    expect(calls.some((c) => c.name === "eva_nfse_certificate_report")).toBe(true);
  });

  it("empresa sem certificado cadastrado falha com certificado_invalido", async () => {
    const { deps, calls } = setup({
      jobs: [rawJob("a", EMP_A)],
      runtime: () => ({ pfxBase64: null, password: null }),
    });
    await runNfseDirectTick(deps);
    expect((reports(calls)[0].args.p_data as Record<string, unknown>).reasonCode).toBe(
      "certificado_invalido",
    );
  });

  it("devolve a chave de acesso e o dpsId no report quando a nota sai", async () => {
    const { deps, calls, provider } = setup({ jobs: [rawJob("a", EMP_A)] });
    provider.nextEmit({
      state: "issued",
      note: {
        number: "55",
        verificationCode: null,
        lotCode: null,
        protocol: null,
        issCents: 120,
        cancelled: false,
        pdfBase64: null,
        xmlBase64: null,
        accessKey: KEY,
        dpsId: "DPS123",
      },
    });
    await runNfseDirectTick(deps);
    const data = reports(calls)[0].args.p_data as Record<string, unknown>;
    expect(data.accessKey).toBe(KEY);
    expect(data.dpsId).toBe("DPS123");
    expect(provider.emitted[0].service.codigoTributacaoNacional).toBe("040101");
  });

  it("cancelamento passa a chave e o rpsNumber ao provedor", async () => {
    const { deps, provider } = setup({
      jobs: [
        rawJob("a", EMP_A, {
          operation: "CANCELAR",
          invoiceNumber: "55",
          accessKey: KEY,
          tomador: null,
          service: null,
        }),
      ],
    });
    const spy = vi.spyOn(provider, "cancelar");
    const receipt = await runNfseDirectTick(deps);
    expect(receipt.cancelled).toBe(1);
    expect(spy).toHaveBeenCalledWith(
      expect.objectContaining({ accessKey: KEY, rpsNumber: 7, invoiceNumber: "55" }),
    );
    expect(provider.lookups[0].accessKey).toBe(KEY);
  });

  it("nota sem emitente falha como configuracao_incompleta", async () => {
    const { deps, calls, createProvider } = setup({
      jobs: [rawJob("a", EMP_A, { emitente: null })],
    });
    await runNfseDirectTick(deps);
    expect((reports(calls)[0].args.p_data as Record<string, unknown>).reasonCode).toBe(
      "configuracao_incompleta",
    );
    expect(createProvider).not.toHaveBeenCalled();
  });
});
