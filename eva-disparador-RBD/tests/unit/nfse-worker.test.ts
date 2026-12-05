import { describe, expect, it, vi } from "vitest";
import {
  isValidTaxDocument,
  parseNfseJob,
  runNfseJob,
  runNfseWorker,
  type NfseJob,
  type NfseWorkerService,
} from "../../supabase/functions/_shared/nfse-worker.ts";
import {
  BrasilNfeProviderError,
  createFakeBrasilNfeProvider,
} from "../../supabase/functions/_shared/providers/brasilnfe.ts";

const baseJob: NfseJob = {
  invoiceId: "11111111-1111-4111-8111-111111111111",
  empresaId: "22222222-2222-4222-8222-222222222222",
  operation: "EMITIR",
  attempts: 1,
  rpsNumber: 7,
  serieRps: "A",
  ambiente: "HOMOLOGACAO",
  lotCode: null,
  invoiceNumber: null,
  amountCents: 3990,
  competenceDate: "2026-10-25",
  issueDate: "2026-10-26",
  cancelRequested: false,
  tomador: { document: "52998224725", name: "Maria Teste", email: null },
  service: {
    description: "Serviços de telemedicina",
    itemListaServico: "040101",
    cnae: "8630504",
    codTributacaoMunicipio: null,
    municipioPrestacaoIbge: "4106902",
    aliquotaIssBps: 300,
    regime: "SIMPLES_NACIONAL",
  },
};

const cancelJob: NfseJob = {
  ...baseJob,
  operation: "CANCELAR",
  invoiceNumber: "9",
  tomador: null,
  service: null,
};

describe("documento do tomador", () => {
  it("aceita CPF e CNPJ com dígitos corretos e recusa o resto", () => {
    expect(isValidTaxDocument("52998224725")).toBe(true);
    expect(isValidTaxDocument("11222333000181")).toBe(true);
    expect(isValidTaxDocument("11111111111")).toBe(false);
    expect(isValidTaxDocument("52998224724")).toBe(false);
    expect(isValidTaxDocument("")).toBe(false);
  });
});

describe("runNfseJob", () => {
  it("emite e devolve os dados da nota; nunca liga o e-mail do provedor", async () => {
    const provider = createFakeBrasilNfeProvider();
    const out = await runNfseJob(baseJob, provider);
    expect(out.outcome).toBe("ISSUED");
    expect(out.data.invoiceNumber).toBe("FAKE-7");
    expect(provider.emitted[0].sendEmail).toBe(false);
    expect(provider.emitted[0].internalId).toBe(baseJob.invoiceId);
  });

  it("sem CPF/CNPJ válido, recusa sem chamar o provedor", async () => {
    const provider = createFakeBrasilNfeProvider();
    const out = await runNfseJob(
      { ...baseJob, tomador: { document: "", name: "Ana", email: null } },
      provider,
    );
    expect(out).toMatchObject({ outcome: "FAILED", data: { reasonCode: "tomador_sem_documento" } });
    expect(provider.emitted).toHaveLength(0);
  });

  it("resposta desconhecida vira UNKNOWN e a consulta acha a nota sem emitir de novo", async () => {
    const provider = createFakeBrasilNfeProvider();
    provider.nextEmit(
      new BrasilNfeProviderError(504, "timeout", "unknown", "tempo_esgotado", "demorou"),
    );
    expect((await runNfseJob(baseJob, provider)).outcome).toBe("UNKNOWN");
    const again = await runNfseJob({ ...baseJob, operation: "CONSULTAR" }, provider);
    expect(again.outcome).toBe("ISSUED");
    expect(provider.emitted).toHaveLength(1);
  });

  it("erro fora do provedor na emissão vira UNKNOWN (consulta antes de emitir de novo)", async () => {
    const provider = createFakeBrasilNfeProvider();
    const broken = {
      ...provider,
      emitir: async () => {
        throw new TypeError("network error");
      },
      consultar: async () => {
        throw new TypeError("network error");
      },
    };
    expect((await runNfseJob(baseJob, broken)).outcome).toBe("UNKNOWN");
    expect((await runNfseJob({ ...baseJob, operation: "CONSULTAR" }, broken)).outcome).toBe(
      "RETRY",
    );
    expect((await runNfseJob(cancelJob, broken)).outcome).toBe("CANCEL_PENDING");
  });

  it("CONSULTAR sem chave consulta pelo id da DPS (passa a série ao provedor)", async () => {
    const provider = createFakeBrasilNfeProvider();
    const consultar = vi.spyOn(provider, "consultar");
    await runNfseJob({ ...baseJob, operation: "CONSULTAR", serieRps: "1" }, provider);
    expect(consultar).toHaveBeenCalledWith(
      expect.objectContaining({ rpsNumber: 7, serieRps: "1" }),
    );
    expect(consultar.mock.calls[0][0]).not.toHaveProperty("accessKey");
  });

  it("recusa do provedor é FAILED; token inválido e limite são RETRY", async () => {
    const provider = createFakeBrasilNfeProvider();
    provider.nextEmit(
      new BrasilNfeProviderError(200, "validation", "rejected", "dados_invalidos", "x"),
    );
    expect((await runNfseJob(baseJob, provider)).outcome).toBe("FAILED");
    provider.nextEmit(
      new BrasilNfeProviderError(401, "authentication", "rejected", "token_invalido", "x"),
    );
    expect((await runNfseJob(baseJob, provider)).outcome).toBe("RETRY");
    provider.nextEmit(
      new BrasilNfeProviderError(429, "rate_limit", "retryable", "limite_de_chamadas", "x"),
    );
    expect((await runNfseJob(baseJob, provider)).outcome).toBe("RETRY");
  });

  it("cancela a nota emitida e não cancela duas vezes", async () => {
    const provider = createFakeBrasilNfeProvider();
    provider.nextLookup({
      state: "issued",
      note: {
        number: "9",
        verificationCode: null,
        lotCode: null,
        protocol: null,
        issCents: null,
        cancelled: true,
        pdfBase64: null,
        xmlBase64: null,
      },
    });
    expect((await runNfseJob(cancelJob, provider)).outcome).toBe("CANCELLED");
    expect(provider.cancelled).toHaveLength(0);
    expect((await runNfseJob(cancelJob, provider)).outcome).toBe("CANCELLED");
    expect(provider.cancelled).toEqual([
      { invoiceNumber: "9", reason: "Pagamento estornado ou cancelado no Asaas." },
    ]);
  });

  it("cancelamento recusado é FAILED; indisponibilidade é CANCEL_PENDING", async () => {
    const provider = createFakeBrasilNfeProvider();
    provider.nextLookup({ state: "not_found" });
    provider.nextCancel(
      new BrasilNfeProviderError(200, "validation", "rejected", "cancelamento_recusado", "x"),
    );
    expect((await runNfseJob(cancelJob, provider)).outcome).toBe("FAILED");
    provider.nextLookup({ state: "not_found" });
    provider.nextCancel(
      new BrasilNfeProviderError(503, "unavailable", "unknown", "provedor_indisponivel", "x"),
    );
    expect((await runNfseJob(cancelJob, provider)).outcome).toBe("CANCEL_PENDING");
  });
});

function fakeService(claimed: unknown[]) {
  const calls: Array<{ name: string; args?: Record<string, unknown> }> = [];
  const service: NfseWorkerService = {
    rpc: async (name, args) => {
      calls.push({ name, args });
      if (name === "eva_nfse_sweep") return { data: { enqueued: 2 }, error: null };
      if (name === "eva_nfse_claim") return { data: claimed, error: null };
      return { data: { ok: true }, error: null };
    },
  };
  return { service, calls };
}

const enabledEnv = (name: string) => (name === "EVA_NFSE_WORKER_ENABLED" ? "true" : undefined);

describe("runNfseWorker", () => {
  it("desligado por padrão: não toca o banco nem o provedor", async () => {
    const { service, calls } = fakeService([]);
    const receipt = await runNfseWorker({ service, env: () => undefined });
    expect(receipt).toMatchObject({ enabled: false, claimed: 0, externalEffects: false });
    expect(calls).toHaveLength(0);
  });

  it("ligado sem BRASILNFE_TOKEN: não processa nada", async () => {
    const { service, calls } = fakeService([]);
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const receipt = await runNfseWorker({ service, env: enabledEnv });
    expect(receipt).toMatchObject({ enabled: true, configured: false });
    expect(calls).toHaveLength(0);
    error.mockRestore();
  });

  it("varre, pega, emite e reporta; o CPF nunca vai para o banco nem para o log", async () => {
    const { service, calls } = fakeService([baseJob]);
    const provider = createFakeBrasilNfeProvider();
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const receipt = await runNfseWorker({ service, provider, env: enabledEnv });
    expect(receipt).toMatchObject({ enqueued: 2, claimed: 1, issued: 1, externalEffects: true });
    expect(calls.map((c) => c.name)).toEqual([
      "eva_nfse_sweep",
      "eva_nfse_claim",
      "eva_nfse_report",
    ]);
    const report = calls[2].args as { p_outcome: string };
    expect(report.p_outcome).toBe("ISSUED");
    expect(JSON.stringify(calls[2].args)).not.toContain("52998224725");
    expect(error.mock.calls.map((c) => String(c[0])).join("\n")).not.toContain("52998224725");
    error.mockRestore();
  });

  it("ignora nota malformada da fila sem derrubar a rodada", async () => {
    const { service } = fakeService([{ invoiceId: "x" }]);
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const receipt = await runNfseWorker({
      service,
      provider: createFakeBrasilNfeProvider(),
      env: enabledEnv,
    });
    expect(receipt.claimed).toBe(0);
    expect(parseNfseJob({ invoiceId: "x" })).toBeNull();
    error.mockRestore();
  });
});
