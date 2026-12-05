/**
 * Adaptador de NFS-e da BrasilNFe (https://www.brasilnfe.com.br/docs).
 *
 * Interface de domínio (`BrasilNfeProvider`) sem tipo do provedor vazando: quem chama manda
 * a nota em centavos e campos do domínio e recebe um resultado já classificado ou um
 * `BrasilNfeProviderError`. Operações: emitir, consultar status, cancelar e baixar PDF/XML.
 *
 * A empresa prestadora é identificada pelo token (cabeçalho `Token`), então o CNPJ do
 * prestador não vai no corpo. O token entra só por parâmetro (vem de BRASILNFE_TOKEN na
 * Edge), nunca é gravado nem aparece em log.
 *
 * Retentativa: desligada (`NO_RETRY`). Quem retenta é a fila (`eva_nfse_invoices`), que depois
 * de uma resposta desconhecida consulta antes de emitir de novo, para nunca duplicar a nota.
 *
 * Pontos a confirmar na homologação (a documentação deixa em aberto): o valor de `Status` por
 * nota, o código de cancelamento aceito em cada município e a presença de endereço do tomador.
 */
import {
  type FetchLike,
  NO_RETRY,
  type ProviderRuntime,
  ProviderTransportError,
  type RetryPolicy,
  callProvider,
  fetchProvider,
} from "./core.ts";

export const BRASILNFE_API_URL = "https://api.brasilnfe.com.br/services/fiscal";
const BRASILNFE_TIMEOUT_MS = 45_000;

export type NfseEnvironment = "HOMOLOGACAO" | "PRODUCAO";
export type NfseRegime = "SIMPLES_NACIONAL" | "MEI" | "LUCRO_PRESUMIDO" | "LUCRO_REAL";

export type BrasilNfeFailureCategory =
  | "validation"
  | "authentication"
  | "rate_limit"
  | "unavailable"
  | "timeout"
  | "unknown";

export class BrasilNfeProviderError extends Error {
  constructor(
    public readonly status: number | null,
    public readonly category: BrasilNfeFailureCategory,
    /** `unknown` = o provedor pode ter processado; consulte antes de emitir de novo. */
    public readonly outcome: "rejected" | "retryable" | "unknown",
    public readonly code: string,
    /** Frase segura (sem documento) em português para mostrar na tela. */
    public readonly safeMessage: string,
  ) {
    super("O provedor de NFS-e recusou ou não confirmou a operação.");
  }
}

export type NfseEmitInput = {
  environment: NfseEnvironment;
  /** Número do RPS e do lote: o mesmo valor, gerado pela fila. */
  rpsNumber: number;
  serieRps: string;
  /** Chave de negócio estável (id da nota na fila). */
  internalId: string;
  issueDate: string;
  competenceDate: string;
  sendEmail: boolean;
  amountCents: number;
  tomador: { document: string; name: string; email: string | null };
  service: {
    description: string;
    itemListaServico: string;
    cnae: string;
    codTributacaoMunicipio: string | null;
    municipioPrestacaoIbge: string;
    aliquotaIssBps: number;
    regime: NfseRegime;
    /** Emissor Nacional: código de tributação nacional (6 dígitos). */
    codigoTributacaoNacional?: string | null;
    /** Emissor Nacional: código NBS (9 dígitos). */
    codigoNbs?: string | null;
  };
};

export type NfseDocuments = { pdfBase64: string | null; xmlBase64: string | null };

export type NfseIssuedNote = NfseDocuments & {
  number: string;
  verificationCode: string | null;
  lotCode: string | null;
  protocol: string | null;
  issCents: number | null;
  cancelled: boolean;
  /** Emissor Nacional: chave de acesso de 50 dígitos. */
  accessKey?: string | null;
  /** Emissor Nacional: id da DPS enviada. */
  dpsId?: string | null;
};

export type NfseIssueResult =
  | { state: "issued"; note: NfseIssuedNote }
  | { state: "processing"; lotCode: string | null; protocol: string | null };

export type NfseLookupResult =
  | { state: "issued"; note: NfseIssuedNote }
  | { state: "processing"; lotCode: string | null; protocol: string | null }
  | { state: "not_found" };

export type NfseCancelResult = { state: "cancelled" } | { state: "processing" };

export type NfseLookupRef = {
  rpsNumber: number;
  lotCode: string | null;
  /** Emissor Nacional: chave de acesso, quando já conhecida. */
  accessKey?: string | null;
  /** Emissor Nacional: id da DPS gravado na nota antes do envio. */
  dpsId?: string | null;
};

export interface BrasilNfeProvider {
  emitir(input: NfseEmitInput): Promise<NfseIssueResult>;
  consultar(ref: NfseLookupRef): Promise<NfseLookupResult>;
  cancelar(input: {
    environment: NfseEnvironment;
    invoiceNumber: string;
    reason: string;
    /** Emissor Nacional: o cancelamento usa a chave de acesso. */
    accessKey?: string | null;
    rpsNumber?: number;
  }): Promise<NfseCancelResult>;
  /** PDF e XML da nota já emitida (a consulta devolve os dois em base64). */
  baixarDocumentos(ref: NfseLookupRef): Promise<NfseDocuments | null>;
}

// ── Helpers de leitura segura (a resposta do provedor entra como unknown) ─────────────────

type Json = Record<string, unknown>;

function asObject(value: unknown): Json {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Json)
    : {};
}
function asString(value: unknown): string | null {
  if (typeof value === "string" && value.trim() !== "") return value.trim();
  if (typeof value === "number" && Number.isFinite(value)) return String(value);
  return null;
}
function asNumber(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

/** Frase segura: tira sequências longas de dígitos (CPF/CNPJ) e corta o tamanho. */
export function sanitizeProviderText(value: unknown): string {
  const text = typeof value === "string" ? value : "";
  return text
    .replace(/\d{6,}/g, "***")
    .replace(/[\r\n\t]+/g, " ")
    .trim()
    .slice(0, 200);
}

function safeProviderCode(value: string): string {
  return value.replace(/[^a-z0-9_]/g, "_").slice(0, 80) || "erro_do_provedor";
}

const REGIME_CODE: Record<NfseRegime, number> = {
  SIMPLES_NACIONAL: 6,
  MEI: 5,
  LUCRO_PRESUMIDO: 0,
  LUCRO_REAL: 0,
};

const ENVIRONMENT_CODE: Record<NfseEnvironment, number> = { PRODUCAO: 1, HOMOLOGACAO: 2 };

/** Corpo de EnviarNotaFiscalServico. Reais com duas casas; alíquota em %. */
export function buildEmitBody(input: NfseEmitInput): Json {
  const aliquota = input.service.aliquotaIssBps / 100;
  return {
    TipoAmbiente: ENVIRONMENT_CODE[input.environment],
    Lote: input.rpsNumber,
    nFSInfo: [
      {
        SerieRps: input.serieRps,
        NumeroRps: input.rpsNumber,
        IdentificadorInterno: input.internalId,
        EnviarEmail: input.sendEmail,
        DataCompetencia: input.competenceDate,
        DataEmissao: input.issueDate,
        Tomador: {
          CpfCnpj: input.tomador.document,
          NmTomador: input.tomador.name,
          ...(input.tomador.email ? { Contato: { Email: input.tomador.email } } : {}),
        },
        Servico: {
          Descricao: input.service.description,
          ItemListaServico: input.service.itemListaServico,
          CodigoCnae: input.service.cnae,
          ...(input.service.codTributacaoMunicipio
            ? { CodTributacaoMunicipio: input.service.codTributacaoMunicipio }
            : {}),
          CodMunicipioPrestacao: input.service.municipioPrestacaoIbge,
          CodMunicipioIncidencia: input.service.municipioPrestacaoIbge,
          RegimeEspecialTributacao: REGIME_CODE[input.service.regime],
          IssRetido: false,
          Valores: {
            ValorServico: Math.round(input.amountCents) / 100,
            Aliquota: aliquota,
            ...(input.service.regime === "SIMPLES_NACIONAL"
              ? { AliquotaSimplesNacional: aliquota }
              : {}),
          },
        },
      },
    ],
  };
}

function failureFor(status: number, body: Json): BrasilNfeProviderError {
  const text = sanitizeProviderText(body.Error ?? body.error ?? body.message ?? body.Message);
  if (status === 401 || status === 403) {
    return new BrasilNfeProviderError(
      status,
      "authentication",
      "rejected",
      "token_invalido",
      "O token da BrasilNFe foi recusado. Confira o segredo BRASILNFE_TOKEN.",
    );
  }
  if (status === 429) {
    return new BrasilNfeProviderError(
      status,
      "rate_limit",
      "retryable",
      "limite_de_chamadas",
      "A BrasilNFe pediu para tentar de novo mais tarde.",
    );
  }
  if (status >= 500) {
    return new BrasilNfeProviderError(
      status,
      "unavailable",
      // A emissão pode ter sido processada antes do erro: a fila consulta antes de repetir.
      "unknown",
      "provedor_indisponivel",
      "A BrasilNFe está indisponível no momento.",
    );
  }
  return new BrasilNfeProviderError(
    status,
    "validation",
    "rejected",
    status === 404 ? "nao_encontrado" : "dados_recusados",
    text || "A BrasilNFe recusou os dados da nota.",
  );
}

async function postJson(
  fetchImpl: FetchLike,
  token: string,
  baseUrl: string,
  path: string,
  body: Json,
): Promise<Json> {
  let response: Response;
  try {
    response = await fetchProvider(
      fetchImpl,
      `${baseUrl}${path}`,
      {
        method: "POST",
        headers: { Token: token, "Content-Type": "application/json" },
        body: JSON.stringify(body),
      },
      BRASILNFE_TIMEOUT_MS,
    );
  } catch (error) {
    if (error instanceof ProviderTransportError && error.kind === "timeout") {
      throw new BrasilNfeProviderError(
        504,
        "timeout",
        "unknown",
        "tempo_esgotado",
        "A BrasilNFe demorou demais para responder.",
      );
    }
    throw new BrasilNfeProviderError(
      null,
      "unknown",
      "unknown",
      "provedor_inacessivel",
      "Não foi possível falar com a BrasilNFe.",
    );
  }
  const parsed = asObject(await response.json().catch(() => ({})));
  if (!response.ok) throw failureFor(response.status, parsed);
  return parsed;
}

function parseNote(raw: unknown, lot: Json): NfseIssuedNote | null {
  const note = asObject(raw);
  const number = asString(note.NumeroNFSe);
  if (!number) return null;
  const valores = asObject(note.Valores);
  const iss = asNumber(valores.ValorISS);
  return {
    number,
    verificationCode: asString(note.CodVerificacao),
    lotCode: asString(lot.CodLote),
    protocol: asString(lot.Protocolo),
    issCents: iss === null ? null : Math.round(iss * 100),
    cancelled: note.Cancelada === true,
    pdfBase64: asString(note.Base64Doc),
    xmlBase64: asString(note.Base64Xml),
  };
}

/** Lê a resposta de EnviarNotaFiscalServico e BuscarNotaFiscalServico (mesmo formato). */
function parseLot(body: Json): NfseLookupResult {
  const statusLote = asNumber(body.StatusLote);
  const notes = Array.isArray(body.Notas) ? body.Notas : [];
  const lotCode = asString(body.CodLote) ?? asString(body.Lote);
  const protocol = asString(body.Protocolo);
  if (statusLote === 3 || statusLote === 4) {
    const detail =
      sanitizeProviderText(body.Error) ||
      sanitizeProviderText(asObject(notes[0]).Erro) ||
      "A prefeitura ou a BrasilNFe recusou a nota.";
    throw new BrasilNfeProviderError(
      200,
      "validation",
      "rejected",
      statusLote === 4 ? "dados_invalidos" : "recusada_pela_prefeitura",
      detail,
    );
  }
  for (const raw of notes) {
    const note = parseNote(raw, body);
    if (note) return { state: "issued", note };
  }
  if (statusLote === 2 || statusLote === 1) return { state: "processing", lotCode, protocol };
  return { state: "not_found" };
}

/** Implementação real (BrasilNFe). */
export function createBrasilNfeProvider(input: {
  token: string;
  baseUrl?: string;
  retry?: RetryPolicy;
  runtime?: ProviderRuntime;
}): BrasilNfeProvider {
  const baseUrl = input.baseUrl ?? BRASILNFE_API_URL;
  const run = <T>(operation: string, attempt: (fetchImpl: FetchLike) => Promise<T>) =>
    callProvider({
      provider: "brasilnfe",
      operation,
      retry: input.retry ?? NO_RETRY,
      runtime: input.runtime,
      attempt,
      classify: (error) =>
        error instanceof BrasilNfeProviderError
          ? {
              reasonCode: safeProviderCode(error.code),
              ...(error.status !== null ? { status: error.status } : {}),
              retryable: error.outcome === "retryable",
            }
          : { reasonCode: "brasilnfe_adapter_unexpected", retryable: false },
    });

  const lookup = (ref: NfseLookupRef) =>
    run("consultar_nfse", async (fetchImpl) =>
      parseLot(
        await postJson(fetchImpl, input.token, baseUrl, "/BuscarNotaFiscalServico", {
          ...(ref.lotCode ? { codLote: ref.lotCode } : {}),
          Rps: [ref.rpsNumber],
        }),
      ),
    );

  return {
    emitir: (note) =>
      run("emitir_nfse", async (fetchImpl) => {
        const result = parseLot(
          await postJson(
            fetchImpl,
            input.token,
            baseUrl,
            "/EnviarNotaFiscalServico",
            buildEmitBody(note),
          ),
        );
        if (result.state === "not_found") {
          throw new BrasilNfeProviderError(
            200,
            "unknown",
            "unknown",
            "resposta_sem_nota",
            "A BrasilNFe respondeu sem informar a nota.",
          );
        }
        return result;
      }),
    consultar: lookup,
    cancelar: (cancel) =>
      run("cancelar_nfse", async (fetchImpl) => {
        const body = await postJson(fetchImpl, input.token, baseUrl, "/CancelarNotaFiscal", {
          TipoAmbiente: ENVIRONMENT_CODE[cancel.environment],
          TipoDocumento: 1,
          NumeroNFSe: cancel.invoiceNumber,
          CodCancelamentoNFSe: 9,
          Justificativa: cancel.reason.slice(0, 1000),
        });
        const status = asNumber(body.Status);
        if (status === 1) return { state: "cancelled" } as const;
        if (status === 2) return { state: "processing" } as const;
        throw new BrasilNfeProviderError(
          200,
          "validation",
          "rejected",
          "cancelamento_recusado",
          sanitizeProviderText(body.Error) ||
            sanitizeProviderText(body.DsMotivo) ||
            "A prefeitura recusou o cancelamento.",
        );
      }),
    baixarDocumentos: async (ref) => {
      const found = await lookup(ref);
      return found.state === "issued"
        ? { pdfBase64: found.note.pdfBase64, xmlBase64: found.note.xmlBase64 }
        : null;
    },
  };
}

/** Implementação falsa para testes: guarda as chamadas, sem rede. */
export type FakeBrasilNfeProvider = BrasilNfeProvider & {
  emitted: NfseEmitInput[];
  lookups: NfseLookupRef[];
  cancelled: Array<{ invoiceNumber: string; reason: string }>;
  /** Próxima emissão responde assim (padrão: nota emitida). */
  nextEmit: (result: NfseIssueResult | BrasilNfeProviderError) => void;
  nextLookup: (result: NfseLookupResult | BrasilNfeProviderError) => void;
  nextCancel: (result: NfseCancelResult | BrasilNfeProviderError) => void;
};

export function createFakeBrasilNfeProvider(): FakeBrasilNfeProvider {
  const emitted: NfseEmitInput[] = [];
  const lookups: NfseLookupRef[] = [];
  const cancelled: Array<{ invoiceNumber: string; reason: string }> = [];
  const emitQueue: Array<NfseIssueResult | BrasilNfeProviderError> = [];
  const lookupQueue: Array<NfseLookupResult | BrasilNfeProviderError> = [];
  const cancelQueue: Array<NfseCancelResult | BrasilNfeProviderError> = [];
  const note = (rpsNumber: number): NfseIssuedNote => ({
    number: `FAKE-${rpsNumber}`,
    verificationCode: `VERIF-${rpsNumber}`,
    lotCode: `LOTE-${rpsNumber}`,
    protocol: null,
    issCents: null,
    cancelled: false,
    pdfBase64: "UERGLWZha2U=",
    xmlBase64: "WE1MLWZha2U=",
  });
  const settle = <T>(value: T | BrasilNfeProviderError): T => {
    if (value instanceof BrasilNfeProviderError) throw value;
    return value;
  };
  return {
    emitted,
    lookups,
    cancelled,
    nextEmit: (result) => void emitQueue.push(result),
    nextLookup: (result) => void lookupQueue.push(result),
    nextCancel: (result) => void cancelQueue.push(result),
    emitir: async (input) => {
      emitted.push(input);
      const queued = emitQueue.shift();
      return queued ? settle(queued) : { state: "issued", note: note(input.rpsNumber) };
    },
    consultar: async (ref) => {
      lookups.push(ref);
      const queued = lookupQueue.shift();
      return queued ? settle(queued) : { state: "issued", note: note(ref.rpsNumber) };
    },
    cancelar: async (input) => {
      cancelled.push({ invoiceNumber: input.invoiceNumber, reason: input.reason });
      const queued = cancelQueue.shift();
      return queued ? settle(queued) : { state: "cancelled" };
    },
    baixarDocumentos: async (ref) => {
      lookups.push(ref);
      return { pdfBase64: "UERGLWZha2U=", xmlBase64: "WE1MLWZha2U=" };
    },
  };
}
