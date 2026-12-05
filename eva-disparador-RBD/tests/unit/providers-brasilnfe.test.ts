import { describe, expect, it } from "vitest";
import {
  BrasilNfeProviderError,
  buildEmitBody,
  createBrasilNfeProvider,
  createFakeBrasilNfeProvider,
  sanitizeProviderText,
  type NfseEmitInput,
} from "../../supabase/functions/_shared/providers/brasilnfe.ts";
import type {
  FetchLike,
  ProviderLogLine,
} from "../../supabase/functions/_shared/providers/core.ts";

const TOKEN = "token-sintetico-brasilnfe";

const emitInput: NfseEmitInput = {
  environment: "HOMOLOGACAO",
  rpsNumber: 321,
  serieRps: "A",
  internalId: "11111111-1111-4111-8111-111111111111",
  issueDate: "2026-10-26",
  competenceDate: "2026-10-25",
  sendEmail: false,
  amountCents: 3990,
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

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function recorder(responses: Array<Response | Error>) {
  const calls: Array<{ url: string; init: RequestInit }> = [];
  const fetchImpl: FetchLike = async (url, init) => {
    calls.push({ url, init });
    const next = responses.shift();
    if (!next) throw new Error("sem resposta combinada");
    if (next instanceof Error) throw next;
    return next;
  };
  return { calls, fetchImpl };
}

describe("adaptador BrasilNFe", () => {
  it("monta o corpo em reais, com homologação, RPS e sem e-mail ao cliente", () => {
    const body = buildEmitBody(emitInput) as {
      TipoAmbiente: number;
      Lote: number;
      nFSInfo: Array<Record<string, unknown>>;
    };
    expect(body.TipoAmbiente).toBe(2);
    expect(body.Lote).toBe(321);
    const nota = body.nFSInfo[0] as {
      NumeroRps: number;
      EnviarEmail: boolean;
      IdentificadorInterno: string;
      Servico: { Valores: { ValorServico: number; Aliquota: number } };
    };
    expect(nota.NumeroRps).toBe(321);
    expect(nota.EnviarEmail).toBe(false);
    expect(nota.IdentificadorInterno).toBe(emitInput.internalId);
    expect(nota.Servico.Valores.ValorServico).toBe(39.9);
    expect(nota.Servico.Valores.Aliquota).toBe(3);
    expect(JSON.stringify(body)).not.toContain(TOKEN);
  });

  it("emite com o cabeçalho Token e devolve a nota", async () => {
    const { calls, fetchImpl } = recorder([
      jsonResponse(200, {
        StatusLote: 1,
        CodLote: "BRNF-1",
        Protocolo: "P1",
        Notas: [
          {
            NumeroNFSe: "1000",
            CodVerificacao: "ABCD",
            Base64Doc: "cGRm",
            Base64Xml: "eG1s",
            Valores: { ValorISS: 1.2 },
          },
        ],
      }),
    ]);
    const provider = createBrasilNfeProvider({ token: TOKEN, runtime: { fetch: fetchImpl } });
    const result = await provider.emitir(emitInput);
    expect(result).toMatchObject({
      state: "issued",
      note: { number: "1000", verificationCode: "ABCD", issCents: 120, pdfBase64: "cGRm" },
    });
    expect(calls[0].url).toBe(
      "https://api.brasilnfe.com.br/services/fiscal/EnviarNotaFiscalServico",
    );
    expect((calls[0].init.headers as Record<string, string>).Token).toBe(TOKEN);
  });

  it("lote aguardando processamento vira processing", async () => {
    const { fetchImpl } = recorder([
      jsonResponse(200, { StatusLote: 2, CodLote: "BRNF-2", Protocolo: "P2", Notas: [] }),
    ]);
    const provider = createBrasilNfeProvider({ token: TOKEN, runtime: { fetch: fetchImpl } });
    expect(await provider.emitir(emitInput)).toEqual({
      state: "processing",
      lotCode: "BRNF-2",
      protocol: "P2",
    });
  });

  it("recusa da prefeitura é rejected e a mensagem sai sem CPF", async () => {
    const { fetchImpl } = recorder([
      jsonResponse(200, { StatusLote: 3, Error: "Tomador 52998224725 inválido", Notas: [] }),
    ]);
    const provider = createBrasilNfeProvider({
      token: TOKEN,
      runtime: { fetch: fetchImpl, logger: () => undefined },
    });
    const error = await provider.emitir(emitInput).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(BrasilNfeProviderError);
    const typed = error as BrasilNfeProviderError;
    expect(typed.outcome).toBe("rejected");
    expect(typed.safeMessage).not.toContain("52998224725");
    expect(typed.safeMessage).toContain("***");
  });

  it("classifica token inválido, limite, 5xx e timeout", async () => {
    const run = async (response: Response | Error) => {
      const { fetchImpl } = recorder([response]);
      const provider = createBrasilNfeProvider({
        token: TOKEN,
        runtime: { fetch: fetchImpl, logger: () => undefined },
      });
      return (await provider.emitir(emitInput).catch((e: unknown) => e)) as BrasilNfeProviderError;
    };
    expect(await run(jsonResponse(401, {}))).toMatchObject({
      category: "authentication",
      outcome: "rejected",
    });
    expect(await run(jsonResponse(429, {}))).toMatchObject({ outcome: "retryable" });
    expect(await run(jsonResponse(503, {}))).toMatchObject({ outcome: "unknown" });
    const timeout = new Error("abortado");
    timeout.name = "AbortError";
    expect(await run(timeout)).toMatchObject({ category: "timeout", outcome: "unknown" });
  });

  it("não escreve o token nem o CPF no log do adaptador", async () => {
    const lines: ProviderLogLine[] = [];
    const { fetchImpl } = recorder([jsonResponse(500, { Error: "falha 52998224725" })]);
    const provider = createBrasilNfeProvider({
      token: TOKEN,
      runtime: { fetch: fetchImpl, logger: (line) => lines.push(line) },
    });
    await provider.emitir(emitInput).catch(() => undefined);
    const text = JSON.stringify(lines);
    expect(lines).toHaveLength(1);
    expect(text).not.toContain(TOKEN);
    expect(text).not.toContain("52998224725");
    expect(lines[0].message).toMatch(/brasilnfe/);
  });

  it("consulta por RPS e baixa PDF e XML da nota emitida", async () => {
    const note = { NumeroNFSe: "1000", Base64Doc: "cGRm", Base64Xml: "eG1s" };
    const { calls, fetchImpl } = recorder([
      jsonResponse(200, { StatusLote: 1, CodLote: "L", Notas: [note] }),
      jsonResponse(200, { StatusLote: 1, CodLote: "L", Notas: [note] }),
    ]);
    const provider = createBrasilNfeProvider({ token: TOKEN, runtime: { fetch: fetchImpl } });
    const found = await provider.consultar({ rpsNumber: 321, lotCode: null });
    expect(found.state).toBe("issued");
    expect(JSON.parse(String(calls[0].init.body))).toEqual({ Rps: [321] });
    expect(await provider.baixarDocumentos({ rpsNumber: 321, lotCode: "L" })).toEqual({
      pdfBase64: "cGRm",
      xmlBase64: "eG1s",
    });
    expect(JSON.parse(String(calls[1].init.body))).toEqual({ codLote: "L", Rps: [321] });
  });

  it("cancela como NFS-e (TipoDocumento 1) e entende processado e aguardando", async () => {
    const { calls, fetchImpl } = recorder([
      jsonResponse(200, { Status: 1 }),
      jsonResponse(200, { Status: 2 }),
      jsonResponse(200, { Status: 3, DsMotivo: "Fora do prazo" }),
    ]);
    const provider = createBrasilNfeProvider({
      token: TOKEN,
      runtime: { fetch: fetchImpl, logger: () => undefined },
    });
    const cancel = { environment: "PRODUCAO" as const, invoiceNumber: "1000", reason: "Estorno" };
    expect(await provider.cancelar(cancel)).toEqual({ state: "cancelled" });
    expect(await provider.cancelar(cancel)).toEqual({ state: "processing" });
    await expect(provider.cancelar(cancel)).rejects.toMatchObject({ outcome: "rejected" });
    const sent = JSON.parse(String(calls[0].init.body));
    expect(sent).toMatchObject({ TipoAmbiente: 1, TipoDocumento: 1, NumeroNFSe: "1000" });
    expect(calls[0].url).toMatch(/CancelarNotaFiscal$/);
  });

  it("sanitizeProviderText mascara dígitos longos", () => {
    expect(sanitizeProviderText("CPF 52998224725 e 12345")).toBe("CPF *** e 12345");
  });

  it("a implementação falsa guarda as chamadas sem rede", async () => {
    const fake = createFakeBrasilNfeProvider();
    const result = await fake.emitir(emitInput);
    expect(result.state).toBe("issued");
    expect(fake.emitted).toHaveLength(1);
    fake.nextEmit(new BrasilNfeProviderError(500, "unavailable", "unknown", "x", "y"));
    await expect(fake.emitir(emitInput)).rejects.toBeInstanceOf(BrasilNfeProviderError);
  });
});
