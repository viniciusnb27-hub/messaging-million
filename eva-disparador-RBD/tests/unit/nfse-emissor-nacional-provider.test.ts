import { gunzipSync, gzipSync } from "node:zlib";
import forge from "node-forge";
import { beforeAll, describe, expect, it } from "vitest";
import {
  createEmissorNacionalProvider,
  loadA1FromPfx,
} from "../../workers/eva-queue/src/nfse/emissor-nacional-provider.ts";
import {
  BrasilNfeProviderError,
  type NfseEmitInput,
} from "../../supabase/functions/_shared/providers/brasilnfe.ts";

const CNPJ = "11222333000181";
const IBGE = "4106902";
const PASSWORD = "senha-de-teste";

function makeCertificate(): { pfxBase64: string; keyPem: string; certPem: string } {
  const keys = forge.pki.rsa.generateKeyPair(1024);
  const cert = forge.pki.createCertificate();
  cert.publicKey = keys.publicKey;
  cert.serialNumber = "01";
  cert.validity.notBefore = new Date(Date.now() - 86_400_000);
  cert.validity.notAfter = new Date(Date.now() + 365 * 86_400_000);
  const attrs = [{ name: "commonName", value: `EMPRESA TESTE LTDA:${CNPJ}` }];
  cert.setSubject(attrs);
  cert.setIssuer(attrs);
  cert.sign(keys.privateKey, forge.md.sha256.create());
  const p12 = forge.pkcs12.toPkcs12Asn1(keys.privateKey, [cert], PASSWORD, { algorithm: "3des" });
  const der = forge.asn1.toDer(p12).getBytes();
  return {
    pfxBase64: forge.util.encode64(der),
    keyPem: forge.pki.privateKeyToPem(keys.privateKey),
    certPem: forge.pki.certificateToPem(cert),
  };
}

type Call = { url: string; method: string; body: unknown; tls: unknown; redirect: unknown };
type Reply = { status: number; json?: unknown; text?: string; headers?: Record<string, string> };

function fakeFetch(handler: (call: Call) => Reply | Promise<Reply>) {
  const calls: Call[] = [];
  const fetchImpl = (async (input: string | URL | Request, init?: RequestInit) => {
    const call: Call = {
      url: String(input),
      method: init?.method ?? "GET",
      body: init?.body ? JSON.parse(String(init.body)) : null,
      tls: (init as { tls?: unknown } | undefined)?.tls,
      redirect: init?.redirect,
    };
    calls.push(call);
    const reply = await handler(call);
    const text = reply.text ?? (reply.json === undefined ? "" : JSON.stringify(reply.json));
    return new Response(text, { status: reply.status, headers: reply.headers });
  }) as unknown as typeof fetch;
  return { fetchImpl, calls };
}

function gunzipField(body: unknown, field: string): string {
  const value = (body as Record<string, string>)[field];
  return gunzipSync(Buffer.from(value, "base64")).toString("utf-8");
}

/** NFS-e mínima válida para o parser, reaproveitando a DPS (e a assinatura) que o provedor enviou. */
function nfseXmlFor(signedDps: string, key: string): string {
  const dps = signedDps.replace(/^<\?xml[^>]*\?>\s*/, "");
  const signature = /<Signature[\s\S]*<\/Signature>/.exec(dps)?.[0] ?? "";
  return (
    `<?xml version="1.0" encoding="UTF-8"?><NFSe versao="1.01" xmlns="http://www.sped.fazenda.gov.br/nfse">` +
    `<infNFSe Id="NFS${key}"><xLocEmi>Curitiba</xLocEmi><xLocPrestacao>Curitiba</xLocPrestacao>` +
    `<nNFSe>321</nNFSe><xTribNac>Servico de teste</xTribNac><verAplic>test</verAplic><ambGer>2</ambGer>` +
    `<tpEmis>1</tpEmis><cStat>100</cStat><dhProc>2026-11-08T10:00:00-03:00</dhProc><nDFSe>1</nDFSe>` +
    `<emit><CNPJ>${CNPJ}</CNPJ><xNome>EMPRESA TESTE LTDA</xNome><enderNac><xLgr>Rua A</xLgr><nro>1</nro>` +
    `<xBairro>Centro</xBairro><cMun>${IBGE}</cMun><UF>PR</UF><CEP>80000000</CEP></enderNac></emit>` +
    `<valores><vISSQN>2.50</vISSQN><vLiq>97.50</vLiq></valores>${dps}</infNFSe>${signature}</NFSe>`
  );
}

function emitInput(overrides: Partial<NfseEmitInput> = {}): NfseEmitInput {
  return {
    environment: "HOMOLOGACAO",
    rpsNumber: 7,
    serieRps: "1",
    internalId: "11111111-1111-4111-8111-111111111111",
    issueDate: "2026-11-08",
    competenceDate: "2026-11-08",
    sendEmail: false,
    amountCents: 10000,
    tomador: { document: "52998224725", name: "Maria Teste", email: null },
    service: {
      description: "Assinatura mensal de telemedicina",
      itemListaServico: "4.01",
      cnae: "8630504",
      codTributacaoMunicipio: null,
      municipioPrestacaoIbge: IBGE,
      aliquotaIssBps: 250,
      regime: "SIMPLES_NACIONAL",
      codigoTributacaoNacional: "040101",
      codigoNbs: "123012200",
    } as NfseEmitInput["service"],
    ...overrides,
  };
}

let cert: ReturnType<typeof makeCertificate>;
beforeAll(() => {
  cert = makeCertificate();
});

function provider(
  fetchImpl: typeof fetch,
  regime: "SIMPLES_NACIONAL" | "MEI" = "SIMPLES_NACIONAL",
) {
  return createEmissorNacionalProvider({
    ambiente: "HOMOLOGACAO",
    certificate: { keyPem: cert.keyPem, certPem: cert.certPem },
    emitente: { cnpj: CNPJ, inscricaoMunicipal: "123456", municipioIbge: IBGE, regime },
    fetchImpl,
    timeoutMs: 5_000,
  });
}

async function failure(promise: Promise<unknown>): Promise<BrasilNfeProviderError> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(BrasilNfeProviderError);
    return error as BrasilNfeProviderError;
  }
  throw new Error("esperava falha");
}

const KEY = `410690222${CNPJ}${"0".repeat(27)}`;

describe("loadA1FromPfx", () => {
  it("lê chave, certificado, titular e validade", () => {
    const a1 = loadA1FromPfx(cert.pfxBase64, PASSWORD);
    expect(a1.keyPem).toContain("PRIVATE KEY");
    expect(a1.certPem).toContain("BEGIN CERTIFICATE");
    expect(a1.subject).toContain(CNPJ);
    expect(a1.expiresOn.getTime()).toBeGreaterThan(Date.now());
  });

  it("recusa senha errada sem repetir a senha na mensagem", () => {
    try {
      loadA1FromPfx(cert.pfxBase64, "outra-senha");
      throw new Error("deveria falhar");
    } catch (error) {
      expect((error as Error).name).toMatch(/Password|Certificate/);
      expect((error as Error).message).not.toContain("outra-senha");
    }
  });
});

describe("emissor nacional: emitir", () => {
  it("assina a DPS, envia com mTLS e devolve a nota com chave, XML e DANFSe", async () => {
    let signedDps = "";
    const { fetchImpl, calls } = fakeFetch((call) => {
      signedDps = gunzipField(call.body, "dpsXmlGZipB64");
      return {
        status: 200,
        json: {
          chaveAcesso: KEY,
          idDps: "x",
          nfseXmlGZipB64: gzipSync(Buffer.from(nfseXmlFor(signedDps, KEY))).toString("base64"),
        },
      };
    });
    const result = await provider(fetchImpl).emitir(emitInput());
    expect(result.state).toBe("issued");
    if (result.state !== "issued") return;
    const note = result.note as typeof result.note & { accessKey: string; dpsId: string };
    expect(note.number).toBe("321");
    expect(note.accessKey).toBe(KEY);
    expect(note.dpsId).toBe(`DPS${IBGE}2${CNPJ}00001000000000000007`);
    expect(note.issCents).toBe(250);
    expect(Buffer.from(note.xmlBase64 ?? "", "base64").toString()).toContain("<NFSe");
    expect(
      Buffer.from(note.pdfBase64 ?? "", "base64")
        .subarray(0, 4)
        .toString(),
    ).toBe("%PDF");
    expect(calls).toHaveLength(1);
    expect(calls[0].method).toBe("POST");
    expect(calls[0].url).toBe("https://sefin.producaorestrita.nfse.gov.br/SefinNacional/nfse");
    expect(calls[0].tls).toEqual({ key: cert.keyPem, cert: cert.certPem });
    expect(signedDps).toContain("<Signature");
    expect(signedDps).toContain('Id="DPS');
  });

  it("rejeição da Receita vira rejected com código e frase sem documento", async () => {
    const { fetchImpl } = fakeFetch(() => ({
      status: 400,
      json: { erros: [{ codigo: "E0312", descricao: "Tomador 52998224725 inválido" }] },
    }));
    const error = await failure(provider(fetchImpl).emitir(emitInput()));
    expect(error.outcome).toBe("rejected");
    expect(error.category).toBe("validation");
    expect(error.code).toBe("e0312");
    expect(error.safeMessage).toContain("E0312");
    expect(error.safeMessage).not.toContain("52998224725");
  });

  it("5xx depois do envio é unknown", async () => {
    const { fetchImpl } = fakeFetch(() => ({ status: 502, text: "<html>bad gateway</html>" }));
    const error = await failure(provider(fetchImpl).emitir(emitInput()));
    expect(error.outcome).toBe("unknown");
    expect(error.category).toBe("unavailable");
  });

  it("falha de rede depois do envio é unknown e timeout é timeout", async () => {
    const net = fakeFetch(() => {
      throw new Error("socket hang up");
    });
    expect((await failure(provider(net.fetchImpl).emitir(emitInput()))).outcome).toBe("unknown");
    const slow = fakeFetch(() => {
      const e = new Error("tempo");
      e.name = "TimeoutError";
      throw e;
    });
    const timeout = await failure(provider(slow.fetchImpl).emitir(emitInput()));
    expect(timeout.category).toBe("timeout");
    expect(timeout.outcome).toBe("unknown");
  });

  it("erro de socket/TLS depois do envio é unknown; só erro de certificado é recusado", async () => {
    const socket = fakeFetch(() => {
      throw new Error("tls connection closed: alert close notify (ssl)");
    });
    const unknown = await failure(provider(socket.fetchImpl).emitir(emitInput()));
    expect(unknown.outcome).toBe("unknown");
    expect(unknown.code).not.toBe("certificado_recusado");
    const cert1 = fakeFetch(() => {
      throw new Error("unable to verify the first certificate");
    });
    const refused = await failure(provider(cert1.fetchImpl).emitir(emitInput()));
    expect(refused.code).toBe("certificado_recusado");
  });

  it("DPS duplicada (E0014) vira unknown para consultar pelo id da DPS antes de reemitir", async () => {
    const { fetchImpl } = fakeFetch(() => ({
      status: 400,
      json: { erros: [{ codigo: "E0014", descricao: "Duplicidade de DPS" }] },
    }));
    const error = await failure(provider(fetchImpl).emitir(emitInput()));
    expect(error.outcome).toBe("unknown");
    expect(error.code).toBe("dps_duplicada");
  });

  it("401 e 403 viram authentication; 429 vira rate_limit retryable", async () => {
    const auth = fakeFetch(() => ({ status: 403 }));
    const error = await failure(provider(auth.fetchImpl).emitir(emitInput()));
    expect(error.category).toBe("authentication");
    const limited = fakeFetch(() => ({ status: 429 }));
    const limit = await failure(provider(limited.fetchImpl).emitir(emitInput()));
    expect(limit.category).toBe("rate_limit");
    expect(limit.outcome).toBe("retryable");
  });

  it("recusa série com letra, sem chamar a Receita", async () => {
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 200 }));
    const error = await failure(provider(fetchImpl).emitir(emitInput({ serieRps: "A" })));
    expect(error.code).toBe("serie_invalida");
    expect(error.outcome).toBe("rejected");
    expect(calls).toHaveLength(0);
  });

  it("exige o código de tributação nacional e o CPF/CNPJ do tomador", async () => {
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 200 }));
    const base = emitInput();
    const noCode = await failure(
      provider(fetchImpl).emitir({
        ...base,
        service: { ...base.service, codigoTributacaoNacional: null } as NfseEmitInput["service"],
      }),
    );
    expect(noCode.code).toBe("codigo_tributacao_ausente");
    const badDoc = await failure(
      provider(fetchImpl).emitir({ ...base, tomador: { ...base.tomador, document: "123" } }),
    );
    expect(badDoc.code).toBe("tomador_invalido");
    expect(calls).toHaveLength(0);
  });

  it("recusa ambiente diferente do configurado", async () => {
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 200 }));
    const error = await failure(provider(fetchImpl).emitir(emitInput({ environment: "PRODUCAO" })));
    expect(error.code).toBe("ambiente_divergente");
    expect(calls).toHaveLength(0);
  });
});

describe("emissor nacional: consultar, cancelar e documentos", () => {
  async function issuedXml(): Promise<string> {
    let xml = "";
    const { fetchImpl } = fakeFetch((call) => {
      xml = nfseXmlFor(gunzipField(call.body, "dpsXmlGZipB64"), KEY);
      return {
        status: 200,
        json: { chaveAcesso: KEY, nfseXmlGZipB64: gzipSync(Buffer.from(xml)).toString("base64") },
      };
    });
    await provider(fetchImpl).emitir(emitInput());
    return xml;
  }

  it("consulta pelo DPS id e depois pela chave", async () => {
    const xml = await issuedXml();
    const { fetchImpl, calls } = fakeFetch((call) =>
      call.url.includes("/dps/")
        ? { status: 200, json: { chaveAcesso: KEY, idDps: "x" } }
        : { status: 200, json: { nfseXmlGZipB64: gzipSync(Buffer.from(xml)).toString("base64") } },
    );
    const result = await provider(fetchImpl).consultar({
      rpsNumber: 7,
      lotCode: null,
      serieRps: "1",
    } as never);
    expect(result.state).toBe("issued");
    expect(calls.map((c) => c.method)).toEqual(["GET", "GET"]);
    expect(calls[0].url).toContain(`/dps/DPS${IBGE}2${CNPJ}00001000000000000007`);
    expect(calls[1].url).toContain(`/nfse/${KEY}`);
    expect(calls[0].tls).toBeTruthy();
  });

  it("consulta pelo id da DPS gravado na nota, não pelo recalculado da configuração", async () => {
    const saved = `DPS${IBGE}2${"98765432000198"}00001000000000000007`;
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 404 }));
    const result = await provider(fetchImpl).consultar({
      rpsNumber: 7,
      lotCode: null,
      serieRps: "1",
      dpsId: saved,
    } as never);
    expect(result).toEqual({ state: "not_found" });
    expect(calls).toHaveLength(1);
    expect(calls[0].url).toContain(`/dps/${saved}`);
  });

  it("não segue redirecionamento e não lê resposta acima de 10 MB", async () => {
    const { fetchImpl, calls } = fakeFetch(() => ({
      status: 200,
      json: { chaveAcesso: KEY },
      headers: { "content-length": String(20 * 1024 * 1024) },
    }));
    const result = await provider(fetchImpl).consultar({
      rpsNumber: 7,
      lotCode: null,
      serieRps: "1",
    } as never);
    // Corpo descartado: sem chave lida, a consulta não segue para /nfse.
    expect(result).toEqual({ state: "not_found" });
    expect(calls).toHaveLength(1);
    expect(calls[0].redirect).toBe("error");
  });

  it("sem content-length, corta a leitura do corpo acima de 10 MB", async () => {
    const big = JSON.stringify({ chaveAcesso: KEY, lixo: "x".repeat(11 * 1024 * 1024) });
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 200, text: big }));
    const result = await provider(fetchImpl).consultar({
      rpsNumber: 7,
      lotCode: null,
      serieRps: "1",
    } as never);
    // Corpo grande demais é descartado: sem chave lida, a consulta não segue para /nfse.
    expect(result).toEqual({ state: "not_found" });
    expect(calls).toHaveLength(1);
  });

  it("DPS sem nota (404) é not_found; sem série e sem chave é erro claro", async () => {
    const { fetchImpl } = fakeFetch(() => ({ status: 404 }));
    const lookup = provider(fetchImpl);
    expect(await lookup.consultar({ rpsNumber: 7, lotCode: null, serieRps: "1" } as never)).toEqual(
      {
        state: "not_found",
      },
    );
    const error = await failure(lookup.consultar({ rpsNumber: 7, lotCode: null }));
    expect(error.code).toBe("serie_ausente");
    // Falta de dado nunca é rejeição definitiva: a nota pode já ter saído.
    expect(error.outcome).toBe("retryable");
  });

  it("consulta sem chave usa o id da DPS com CNPJ alfanumérico sem destruir as letras", async () => {
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 404 }));
    const alfa = createEmissorNacionalProvider({
      ambiente: "HOMOLOGACAO",
      certificate: { keyPem: cert.keyPem, certPem: cert.certPem },
      emitente: {
        cnpj: "12.abc.345/01de-35",
        inscricaoMunicipal: "123456",
        municipioIbge: IBGE,
        regime: "SIMPLES_NACIONAL",
      },
      fetchImpl,
      timeoutMs: 5_000,
    });
    const result = await alfa.consultar({ rpsNumber: 7, lotCode: null, serieRps: "1" } as never);
    expect(result).toEqual({ state: "not_found" });
    expect(calls[0].url).toContain(`/dps/DPS${IBGE}212ABC34501DE3500001000000000000007`);
  });

  it("consulta direto pela chave quando ela existe", async () => {
    const xml = await issuedXml();
    const { fetchImpl, calls } = fakeFetch(() => ({
      status: 200,
      json: { nfseXmlGZipB64: gzipSync(Buffer.from(xml)).toString("base64") },
    }));
    const result = await provider(fetchImpl).consultar({
      rpsNumber: 7,
      lotCode: null,
      accessKey: KEY,
    } as never);
    expect(result.state).toBe("issued");
    expect(calls).toHaveLength(1);
  });

  it("cancela por chave com o evento 101101 assinado", async () => {
    let evento = "";
    const { fetchImpl, calls } = fakeFetch((call) => {
      evento = gunzipField(call.body, "pedidoRegistroEventoXmlGZipB64");
      return {
        status: 200,
        json: { eventoXmlGZipB64: gzipSync(Buffer.from("<evento/>")).toString("base64") },
      };
    });
    const result = await provider(fetchImpl).cancelar({
      environment: "HOMOLOGACAO",
      invoiceNumber: "321",
      reason: "Nota emitida com valor errado",
      accessKey: KEY,
    } as never);
    expect(result).toEqual({ state: "cancelled" });
    expect(calls[0].url).toBe(
      `https://sefin.producaorestrita.nfse.gov.br/SefinNacional/nfse/${KEY}/eventos`,
    );
    expect(evento).toContain("101101");
    expect(evento).toContain("<Signature");
  });

  it("cancelar recusa sem chave ou com motivo curto, sem chamar a Receita", async () => {
    const { fetchImpl, calls } = fakeFetch(() => ({ status: 200 }));
    const p = provider(fetchImpl);
    const noKey = await failure(
      p.cancelar({
        environment: "HOMOLOGACAO",
        invoiceNumber: "1",
        reason: "motivo suficiente aqui",
      }),
    );
    expect(noKey.code).toBe("chave_ausente");
    const short = await failure(
      p.cancelar({
        environment: "HOMOLOGACAO",
        invoiceNumber: "1",
        reason: "curto",
        accessKey: KEY,
      } as never),
    );
    expect(short.code).toBe("motivo_invalido");
    expect(calls).toHaveLength(0);
  });

  it("cancelamento rejeitado vira rejected", async () => {
    const { fetchImpl } = fakeFetch(() => ({
      status: 422,
      json: { erro: [{ codigo: "E0840", descricao: "Prazo de cancelamento expirado" }] },
    }));
    const error = await failure(
      provider(fetchImpl).cancelar({
        environment: "HOMOLOGACAO",
        invoiceNumber: "1",
        reason: "Nota emitida com valor errado",
        accessKey: KEY,
      } as never),
    );
    expect(error.outcome).toBe("rejected");
    expect(error.safeMessage).toContain("E0840");
  });

  it("baixa XML e DANFSe pela consulta", async () => {
    const xml = await issuedXml();
    const { fetchImpl } = fakeFetch(() => ({
      status: 200,
      json: { nfseXmlGZipB64: gzipSync(Buffer.from(xml)).toString("base64") },
    }));
    const docs = await provider(fetchImpl).baixarDocumentos({
      rpsNumber: 7,
      lotCode: null,
      accessKey: KEY,
    } as never);
    expect(docs?.xmlBase64).toBeTruthy();
    expect(
      Buffer.from(docs?.pdfBase64 ?? "", "base64")
        .subarray(0, 4)
        .toString(),
    ).toBe("%PDF");
  });

  it("mensagens de erro nunca carregam documento nem senha", async () => {
    const { fetchImpl } = fakeFetch(() => ({
      status: 400,
      json: {
        erros: [
          { codigo: "E1", descricao: "CNPJ 11222333000181 e CPF 52998224725", complemento: "x" },
        ],
      },
    }));
    const error = await failure(provider(fetchImpl).emitir(emitInput()));
    expect(error.safeMessage).not.toMatch(/\d{6,}/);
    expect(error.safeMessage).not.toContain(PASSWORD);
  });
});
