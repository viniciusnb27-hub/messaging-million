/**
 * Provedor de NFS-e direto no Emissor Nacional (Sefin Nacional / ADN), sem intermediária.
 *
 * Roda só no worker Bun. O HTTP é o `fetch` nativo do Bun com `tls: { key, cert }` (mTLS).
 * Não use `NfseClient`/`HttpClient` da open-nfse: no Bun o undici ignora o certificado.
 * Da lib entram só funções puras (montar, validar e assinar a DPS, evento de cancelamento,
 * ler a NFS-e, gerar o DANFSe).
 *
 * Segurança: o certificado entra por parâmetro e fica só em memória. Nunca é logado, e o XML,
 * a senha e o documento do tomador não aparecem em mensagem de erro.
 */
import {
  AMBIENTE_ENDPOINTS,
  Ambiente,
  JustificativaCancelamento,
  OpcaoSimplesNacional,
  RegimeApuracaoSimplesNacional,
  RegimeEspecialTributacao,
  TipoAmbienteDps,
  buildCancelamentoXml,
  buildDps,
  buildDpsId,
  buildDpsXml,
  buildEventoPedidoId,
  gerarDanfse,
  parseNfseXml,
  parsePfx,
  receitaRejectionFromPostError,
  receitaRejectionFromResponseErro,
  signDpsXml,
  signPedRegEventoXml,
  validateDpsXml,
  validatePedRegEventoXml,
} from "open-nfse";
import { gunzipSync, gzipSync } from "node:zlib";
import {
  BrasilNfeProviderError,
  type BrasilNfeProvider,
  type NfseCancelResult,
  type NfseDocuments,
  type NfseEmitInput,
  type NfseEnvironment,
  type NfseIssueResult,
  type NfseIssuedNote,
  type NfseLookupRef,
  type NfseLookupResult,
  type NfseRegime,
  sanitizeProviderText,
} from "../../../../supabase/functions/_shared/providers/brasilnfe.ts";

export type EmissorNacionalEmitente = {
  cnpj: string;
  inscricaoMunicipal: string | null;
  municipioIbge: string;
  regime: NfseRegime;
};

export type EmissorNacionalOptions = {
  ambiente: NfseEnvironment;
  certificate: { keyPem: string; certPem: string };
  emitente: EmissorNacionalEmitente;
  /** Só para testes. Em produção é o `fetch` do Bun. */
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
};

/** Campos extras do Emissor Nacional (a F3 os acrescenta aos tipos da BrasilNFe, todos opcionais). */
type EmissorNote = NfseIssuedNote & { accessKey: string | null; dpsId: string | null };
type EmissorLookupRef = NfseLookupRef & {
  accessKey?: string | null;
  serieRps?: string | null;
  /** Id da DPS gravado na nota antes do envio (claim). Tem prioridade sobre o recalculado. */
  dpsId?: string | null;
};
/** Formato de buildDpsId: DPS + município 7 + tipo 1 + inscrição 14 + série 5 + nDPS 15. */
const REGEX_DPS_ID = /^DPS[0-9]{7}[12][0-9A-Z]{14}[0-9]{5}[0-9]{15}$/;
type EmissorEmitInput = NfseEmitInput & {
  service: NfseEmitInput["service"] & {
    codigoTributacaoNacional?: string | null;
    codigoNbs?: string | null;
  };
};
type EmissorCancelInput = {
  environment: NfseEnvironment;
  invoiceNumber: string;
  reason: string;
  accessKey?: string | null;
  rpsNumber?: number;
};

const DEFAULT_TIMEOUT_MS = 45_000;
const MAX_RESPONSE_CHARS = 10 * 1024 * 1024;
const REGEX_CHAVE = /^[0-9]{8}(?:1[0-9]{14}|2[0-9A-Z]{14})[0-9]{27}$/;

// ── Certificado ───────────────────────────────────────────────────────────────────────────

/**
 * Lê o .pfx (base64) e devolve chave e certificado em PEM. Lança os erros da open-nfse
 * (`ExpiredCertificateError`, `InvalidCertificatePasswordError`, `InvalidCertificateError`):
 * o runner decide o `reasonCode` pelo `error.name`. Nunca coloca a senha em mensagem.
 */
export function loadA1FromPfx(
  pfxBase64: string,
  password: string,
): { keyPem: string; certPem: string; subject: string; expiresOn: Date } {
  const parsed = parsePfx(Buffer.from(pfxBase64, "base64"), password);
  return {
    keyPem: parsed.keyPem,
    certPem: parsed.certPem,
    subject: parsed.subject,
    expiresOn: parsed.expiresOn,
  };
}

// ── Erros ─────────────────────────────────────────────────────────────────────────────────

function providerError(
  status: number | null,
  category: BrasilNfeProviderError["category"],
  outcome: BrasilNfeProviderError["outcome"],
  code: string,
  safeMessage: string,
): BrasilNfeProviderError {
  return new BrasilNfeProviderError(status, category, outcome, code, safeMessage);
}

function validationError(code: string, message: string): BrasilNfeProviderError {
  return providerError(null, "validation", "rejected", code, message);
}

function safeCode(value: string): string {
  return (
    value
      .toLowerCase()
      .replace(/[^a-z0-9_]/g, "_")
      .slice(0, 80) || "rejeicao_da_receita"
  );
}

function isCertificateTransportFailure(error: unknown): boolean {
  const text = error instanceof Error ? `${error.name} ${error.message}` : String(error);
  // Só termos de certificado/handshake. "tls", "ssl" e "alert" soltos aparecem também em socket
  // fechado DEPOIS do envio, que não pode virar "certificado recusado" (a nota pode ter saído).
  return /certificate|bad_certificate|unknown ca|handshake failure|unable to verify|self.signed/i.test(
    text,
  );
}

function isTimeout(error: unknown): boolean {
  return error instanceof Error && (error.name === "TimeoutError" || error.name === "AbortError");
}

/** Falha de rede/tempo. Depois do envio o resultado é desconhecido (a fila consulta antes de reemitir). */
function transportFailure(error: unknown, label: string): BrasilNfeProviderError {
  if (isTimeout(error)) {
    return providerError(
      504,
      "timeout",
      "unknown",
      "tempo_esgotado",
      `O Emissor Nacional demorou demais para responder (${label}).`,
    );
  }
  if (isCertificateTransportFailure(error)) {
    return providerError(
      null,
      "authentication",
      "rejected",
      "certificado_recusado",
      "O Emissor Nacional não aceitou o certificado A1. Confira o arquivo, a senha e a validade.",
    );
  }
  return providerError(
    null,
    "unknown",
    "unknown",
    "provedor_inacessivel",
    `Não foi possível falar com o Emissor Nacional (${label}).`,
  );
}

type Json = Record<string, unknown>;

function asObject(value: unknown): Json {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Json)
    : {};
}
function asString(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value.trim() : null;
}

/** Rejeição da Receita (corpo 400/422): código e frase seguros, sem documento. */
function rejectionFromBody(status: number, body: Json): BrasilNfeProviderError {
  const rejection =
    receitaRejectionFromPostError(body as never) ?? receitaRejectionFromResponseErro(body as never);
  if (!rejection) {
    return providerError(
      status,
      "validation",
      "rejected",
      "dados_recusados",
      "O Emissor Nacional recusou os dados da nota.",
    );
  }
  const first = rejection.mensagens[0];
  const text = sanitizeProviderText(
    [first?.descricao, first?.complemento].filter(Boolean).join(" - "),
  );
  const extra = rejection.mensagens.length > 1 ? ` (+${rejection.mensagens.length - 1})` : "";
  return providerError(
    status,
    "validation",
    "rejected",
    safeCode(first?.codigo ?? "rejeicao_da_receita"),
    `${first?.codigo ? `${sanitizeProviderText(first.codigo)}: ` : ""}${text || "Nota recusada pela Receita."}${extra}`.slice(
      0,
      200,
    ),
  );
}

function failureForStatus(status: number, body: Json): BrasilNfeProviderError {
  if (status === 401 || status === 403) {
    return providerError(
      status,
      "authentication",
      "rejected",
      "certificado_recusado",
      "O Emissor Nacional não aceitou o certificado A1 desta empresa.",
    );
  }
  if (status === 429) {
    return providerError(
      status,
      "rate_limit",
      "retryable",
      "limite_de_chamadas",
      "O Emissor Nacional pediu para tentar de novo mais tarde.",
    );
  }
  if (status >= 500) {
    return providerError(
      status,
      "unavailable",
      // Pode ter processado antes do erro: a fila consulta antes de repetir.
      "unknown",
      "provedor_indisponivel",
      "O Emissor Nacional está indisponível no momento.",
    );
  }
  if (status === 404) {
    return providerError(
      status,
      "validation",
      "rejected",
      "nao_encontrado",
      "Nota não encontrada.",
    );
  }
  return rejectionFromBody(status, body);
}

/** Mensagens da Receita no corpo de erro (vazio quando o corpo não é uma rejeição). */
function rejectionMessages(body: Json) {
  const rejection =
    receitaRejectionFromPostError(body as never) ?? receitaRejectionFromResponseErro(body as never);
  return rejection?.mensagens ?? [];
}

// A open-nfse não define o código de DPS duplicada; E0014 é o código do Emissor Nacional.
const DUPLICATE_DPS_CODES = new Set(["E0014"]);
const DUPLICATE_DPS_TEXT =
  /duplicidade|duplicad|j[aá] (?:existe|foi (?:recebid|emitid|registrad|process))/i;
const ALREADY_CANCELLED_TEXT =
  /j[aá] (?:est[aá] |foi |possui |existe )?(?:cancelad|registrad|evento)|duplicidade de evento|evento (?:j[aá] )?registrado/i;

/** A Receita já tem esta DPS: a nota pode existir. Resultado desconhecido, consulta pelo id da DPS. */
function isDuplicateDps(body: Json): boolean {
  return rejectionMessages(body).some(
    (m) =>
      DUPLICATE_DPS_CODES.has((m.codigo ?? "").toUpperCase()) ||
      DUPLICATE_DPS_TEXT.test(m.descricao ?? ""),
  );
}

/** Pedido de cancelamento recusado porque o evento já está registrado (nota já cancelada). */
function isAlreadyCancelled(body: Json): boolean {
  return rejectionMessages(body).some((m) =>
    ALREADY_CANCELLED_TEXT.test(`${m.descricao ?? ""} ${m.complemento ?? ""}`),
  );
}

// ── Montagem ──────────────────────────────────────────────────────────────────────────────

function regimeFor(regime: NfseRegime) {
  if (regime === "MEI") {
    return {
      opSimpNac: OpcaoSimplesNacional.Mei,
      regEspTrib: RegimeEspecialTributacao.Nenhum,
    };
  }
  if (regime === "SIMPLES_NACIONAL") {
    return {
      opSimpNac: OpcaoSimplesNacional.MeEpp,
      regEspTrib: RegimeEspecialTributacao.Nenhum,
      regApTribSN: RegimeApuracaoSimplesNacional.FederalEMunicipalPeloSN,
    };
  }
  return {
    opSimpNac: OpcaoSimplesNacional.NaoOptante,
    regEspTrib: RegimeEspecialTributacao.Nenhum,
  };
}

/** Total aproximado de tributos: a DPS exige um membro. Zero até a empresa informar o IBPT. */
function totTribFor(regime: NfseRegime) {
  if (regime === "MEI") return {};
  if (regime === "SIMPLES_NACIONAL") return { pTotTribSN: 0 };
  return { pTotTrib: { pTotTribFed: 0, pTotTribEst: 0, pTotTribMun: 0 } };
}

function digitsOnly(value: string): string {
  return value.replace(/\D/g, "");
}

/** CNPJ pode ser alfanumérico (IN RFB 2.229/2024): tira só a pontuação e mantém as letras. */
function normalizeCnpj(value: string): string {
  return value.replace(/[./\-\s]/g, "").toUpperCase();
}

function dateAt(value: string, fallback: Date): Date {
  // Meio-dia de Brasília: o formato de data da DPS usa o fuso -03:00, sem virar o dia.
  const parsed = new Date(`${value.slice(0, 10)}T12:00:00-03:00`);
  return Number.isNaN(parsed.getTime()) ? fallback : parsed;
}

function validatedSerie(serieRps: string): string {
  const serie = serieRps.trim();
  if (!/^[0-9]{1,5}$/.test(serie)) {
    throw validationError(
      "serie_invalida",
      "A série da nota no Emissor Nacional deve ter só números (de 1 a 5 dígitos).",
    );
  }
  // O Id da DPS completa com zeros à esquerda, mas a série em si não é zero-padded no XML.
  return String(Number(serie));
}

function validatedNdps(rpsNumber: number): string {
  if (!Number.isSafeInteger(rpsNumber) || rpsNumber < 1) {
    throw validationError("numero_invalido", "O número da DPS deve ser um inteiro maior que zero.");
  }
  return String(rpsNumber);
}

function gzipB64(text: string): string {
  return gzipSync(Buffer.from(text, "utf-8")).toString("base64");
}

function gunzipB64(b64: string): string {
  return gunzipSync(Buffer.from(b64, "base64"), { maxOutputLength: 50 * 1024 * 1024 }).toString(
    "utf-8",
  );
}

function ambienteDps(ambiente: NfseEnvironment): TipoAmbienteDps {
  return ambiente === "PRODUCAO" ? TipoAmbienteDps.Producao : TipoAmbienteDps.Homologacao;
}

// ── Provedor ──────────────────────────────────────────────────────────────────────────────

export function createEmissorNacionalProvider(opts: EmissorNacionalOptions): BrasilNfeProvider {
  const fetchImpl = opts.fetchImpl ?? fetch;
  const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const ambienteLib = opts.ambiente === "PRODUCAO" ? Ambiente.Producao : Ambiente.ProducaoRestrita;
  const endpoints = AMBIENTE_ENDPOINTS[ambienteLib];
  const baseUrl = endpoints.sefin.replace(/\/$/, "");
  const cnpj = normalizeCnpj(opts.emitente.cnpj);
  const municipio = digitsOnly(opts.emitente.municipioIbge);

  function assertEnvironment(environment: NfseEnvironment) {
    if (environment !== opts.ambiente) {
      throw validationError(
        "ambiente_divergente",
        "O ambiente da nota é diferente do ambiente configurado no provedor.",
      );
    }
  }

  /** `fetch` com mTLS. Devolve status e JSON (objeto vazio quando o corpo não é JSON). */
  async function call(
    method: "GET" | "POST",
    path: string,
    body: Json | null,
    label: string,
  ): Promise<{ status: number; json: Json }> {
    let response: Response;
    try {
      const init: RequestInit & { tls: { key: string; cert: string } } = {
        method,
        headers: {
          accept: "application/json",
          ...(body ? { "content-type": "application/json" } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
        signal: AbortSignal.timeout(timeoutMs),
        // Redirecionamento nunca é seguido: o certificado só vai ao host do Emissor Nacional.
        redirect: "error",
        tls: { key: opts.certificate.keyPem, cert: opts.certificate.certPem },
      };
      response = await fetchImpl(`${baseUrl}${path}`, init);
    } catch (error) {
      throw transportFailure(error, label);
    }
    const declared = Number(response.headers.get("content-length"));
    if (Number.isFinite(declared) && declared > MAX_RESPONSE_CHARS) {
      // Resposta grande demais nem é lida (corpo descartado); o status segue para a fila decidir.
      await response.body?.cancel().catch(() => undefined);
      return { status: response.status, json: {} };
    }
    let json: Json = {};
    try {
      const text = await readLimited(response, MAX_RESPONSE_CHARS);
      json = text ? asObject(JSON.parse(text)) : {};
    } catch {
      json = {};
    }
    return { status: response.status, json };
  }

  /**
   * Lê o corpo aos pedaços e aborta acima do limite (resposta sem content-length, ou com
   * content-length falso). Nunca guarda mais que `limit` bytes em memória.
   */
  async function readLimited(response: Response, limit: number): Promise<string> {
    const reader = response.body?.getReader();
    if (!reader) return "";
    const chunks: Uint8Array[] = [];
    let total = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > limit) {
        await reader.cancel().catch(() => undefined);
        throw new Error("resposta grande demais");
      }
      chunks.push(value);
    }
    return Buffer.concat(chunks).toString("utf-8");
  }

  async function buildDocuments(xml: string): Promise<NfseDocuments> {
    const xmlBase64 = Buffer.from(xml, "utf-8").toString("base64");
    let pdfBase64: string | null = null;
    try {
      const pdf = await gerarDanfse(parseNfseXml(xml), {
        ambiente: ambienteLib,
        ...(opts.ambiente === "HOMOLOGACAO"
          ? { urlConsultaPublica: `${endpoints.adn}/consulta` }
          : {}),
      });
      pdfBase64 = Buffer.from(pdf).toString("base64");
    } catch {
      // O DANFSe é local; se falhar, a nota continua emitida e `baixarDocumentos` tenta de novo.
      pdfBase64 = null;
    }
    return { xmlBase64, pdfBase64 };
  }

  async function noteFromXml(
    xml: string,
    fallbackKey: string | null,
    fallbackDpsId: string | null,
  ): Promise<EmissorNote> {
    let nfse: ReturnType<typeof parseNfseXml>;
    try {
      nfse = parseNfseXml(xml);
    } catch {
      throw providerError(
        200,
        "unknown",
        "unknown",
        "resposta_ilegivel",
        "O Emissor Nacional respondeu, mas a nota não pôde ser lida. Consulte antes de emitir de novo.",
      );
    }
    const iss = nfse.infNFSe.valores.vISSQN;
    const documents = await buildDocuments(xml);
    return {
      number: nfse.infNFSe.nNFSe,
      verificationCode: null,
      lotCode: null,
      protocol: null,
      issCents: typeof iss === "number" && Number.isFinite(iss) ? Math.round(iss * 100) : null,
      // O XML da NFS-e não diz se há cancelamento: ele é um evento à parte (cStat só indica a
      // origem da geração). Por isso fica false; o cancelamento duplicado é tratado em `cancelar`.
      cancelled: false,
      accessKey: nfse.infNFSe.chaveAcesso || fallbackKey,
      dpsId: nfse.infNFSe.DPS.infDPS.Id || fallbackDpsId,
      ...documents,
    };
  }

  function dpsIdFor(serieRps: string, rpsNumber: number): string {
    return buildDpsId({
      cLocEmi: municipio,
      tipoInsc: "CNPJ",
      inscricaoFederal: cnpj,
      serie: validatedSerie(serieRps),
      nDPS: validatedNdps(rpsNumber),
    });
  }

  async function fetchByKey(
    key: string,
    dpsId: string | null,
  ): Promise<{ state: "issued"; note: EmissorNote } | { state: "not_found" }> {
    const { status, json } = await call("GET", `/nfse/${key}`, null, "consulta");
    if (status === 404) return { state: "not_found" };
    if (status < 200 || status >= 300) throw failureForStatus(status, json);
    const xmlB64 = asString(json.nfseXmlGZipB64);
    if (!xmlB64) {
      throw providerError(
        status,
        "unknown",
        "unknown",
        "resposta_ilegivel",
        "O Emissor Nacional respondeu sem o XML da nota.",
      );
    }
    return { state: "issued", note: await noteFromXml(gunzipB64(xmlB64), key, dpsId) };
  }

  async function lookup(ref: EmissorLookupRef): Promise<NfseLookupResult> {
    const key = asString(ref.accessKey);
    const savedDpsId = asString(ref.dpsId);
    let dpsId: string | null = savedDpsId && REGEX_DPS_ID.test(savedDpsId) ? savedDpsId : null;
    if (!dpsId && ref.serieRps) {
      try {
        dpsId = dpsIdFor(ref.serieRps, ref.rpsNumber);
      } catch {
        dpsId = null;
      }
    }
    if (key) {
      if (!REGEX_CHAVE.test(key)) {
        throw validationError(
          "chave_invalida",
          "A chave de acesso deve ter 50 caracteres (números e letras maiúsculas).",
        );
      }
      return fetchByKey(key, dpsId);
    }
    if (!dpsId) {
      // Falta dado para montar o id da DPS: a nota pode já ter saído, então nunca é rejeição
      // definitiva (FAILED perderia a nota). A fila tenta de novo.
      throw providerError(
        null,
        "validation",
        "retryable",
        ref.serieRps ? "dps_id_indisponivel" : "serie_ausente",
        "Faltam dados (série ou chave de acesso) para consultar a nota no Emissor Nacional. Nova tentativa depois.",
      );
    }
    const { status, json } = await call("GET", `/dps/${dpsId}`, null, "consulta");
    if (status === 404) return { state: "not_found" };
    if (status < 200 || status >= 300) throw failureForStatus(status, json);
    const found = asString(json.chaveAcesso);
    if (!found || !REGEX_CHAVE.test(found)) return { state: "not_found" };
    return fetchByKey(found, dpsId);
  }

  const provider = {
    async emitir(input: EmissorEmitInput): Promise<NfseIssueResult> {
      assertEnvironment(input.environment);
      const serie = validatedSerie(input.serieRps);
      const nDPS = validatedNdps(input.rpsNumber);
      const cTribNac = digitsOnly(input.service.codigoTributacaoNacional ?? "");
      if (!/^[0-9]{6}$/.test(cTribNac)) {
        throw validationError(
          "codigo_tributacao_ausente",
          "Informe o código de tributação nacional (6 dígitos) na configuração fiscal.",
        );
      }
      const nbs = digitsOnly(input.service.codigoNbs ?? "");
      const document = digitsOnly(input.tomador.document);
      if (document.length !== 11 && document.length !== 14) {
        throw validationError("tomador_invalido", "O CPF ou CNPJ do tomador é inválido.");
      }
      const now = new Date();
      const dhEmi = new Date(now.getTime() - 60_000);
      const dps = (() => {
        try {
          return buildDps({
            emitente: {
              cnpj,
              codMunicipio: municipio,
              ...(opts.emitente.inscricaoMunicipal
                ? { inscricaoMunicipal: opts.emitente.inscricaoMunicipal }
                : {}),
              regime: regimeFor(opts.emitente.regime),
            },
            serie,
            nDPS,
            tpAmb: ambienteDps(opts.ambiente),
            dhEmi,
            dCompet: dateAt(input.competenceDate, now),
            servico: {
              cTribNac,
              ...(nbs ? { cNBS: nbs } : {}),
              descricao: input.service.description,
              codMunicipioPrestacao: digitsOnly(input.service.municipioPrestacaoIbge) || municipio,
            },
            valores: {
              vServ: Math.round(input.amountCents) / 100,
              ...totTribFor(opts.emitente.regime),
            },
            tomador: {
              documento: document.length === 11 ? { CPF: document } : { CNPJ: document },
              nome: input.tomador.name,
              ...(input.tomador.email ? { email: input.tomador.email } : {}),
            },
          });
        } catch (error) {
          throw validationError(
            "dados_invalidos",
            sanitizeProviderText(error instanceof Error ? error.message : "") ||
              "Os dados da nota não passaram na validação.",
          );
        }
      })();
      const dpsId = dps.infDPS.Id;
      let signed: string;
      try {
        const unsigned = buildDpsXml(dps);
        await validateDpsXml(unsigned);
        signed = signDpsXml(unsigned, {
          keyPem: opts.certificate.keyPem,
          certPem: opts.certificate.certPem,
          issuedOn: new Date(0),
          expiresOn: new Date(8.64e15),
          subject: "",
        });
      } catch (error) {
        throw validationError(
          "dados_invalidos",
          sanitizeProviderText(error instanceof Error ? error.message : "") ||
            "Os dados da nota não passaram na validação.",
        );
      }
      const { status, json } = await call(
        "POST",
        "/nfse",
        { dpsXmlGZipB64: gzipB64(signed) },
        "emissão",
      );
      if (status >= 200 && status < 300) {
        const key = asString(json.chaveAcesso);
        const xmlB64 = asString(json.nfseXmlGZipB64);
        if (!key || !xmlB64) {
          throw providerError(
            status,
            "unknown",
            "unknown",
            "resposta_ilegivel",
            "O Emissor Nacional respondeu sem a nota. Consulte antes de emitir de novo.",
          );
        }
        return { state: "issued", note: await noteFromXml(gunzipB64(xmlB64), key, dpsId) };
      }
      if (isDuplicateDps(json)) {
        // A Receita já recebeu esta DPS: a nota pode existir. Desconhecido força consultar pelo id
        // da DPS antes de qualquer nova emissão.
        throw providerError(
          status,
          "unknown",
          "unknown",
          "dps_duplicada",
          "O Emissor Nacional já tem esta DPS. Consulte a nota antes de emitir de novo.",
        );
      }
      throw failureForStatus(status, json);
    },

    async consultar(ref: EmissorLookupRef): Promise<NfseLookupResult> {
      return lookup(ref);
    },

    async cancelar(input: EmissorCancelInput): Promise<NfseCancelResult> {
      assertEnvironment(input.environment);
      const key = asString(input.accessKey);
      if (!key || !REGEX_CHAVE.test(key)) {
        throw validationError(
          "chave_ausente",
          "Falta a chave de acesso de 50 caracteres para cancelar no Emissor Nacional.",
        );
      }
      const reason = input.reason.trim();
      if (reason.length < 15 || reason.length > 255) {
        throw validationError(
          "motivo_invalido",
          "O motivo do cancelamento deve ter de 15 a 255 caracteres.",
        );
      }
      let signed: string;
      try {
        const unsigned = buildCancelamentoXml({
          chaveAcesso: key,
          autor: { CNPJ: cnpj },
          cMotivo: JustificativaCancelamento.Outros,
          xMotivo: reason,
          tpAmb: ambienteDps(opts.ambiente),
          dhEvento: new Date(Date.now() - 60_000),
        });
        await validatePedRegEventoXml(unsigned);
        signed = signPedRegEventoXml(unsigned, {
          keyPem: opts.certificate.keyPem,
          certPem: opts.certificate.certPem,
          issuedOn: new Date(0),
          expiresOn: new Date(8.64e15),
          subject: "",
        });
        // Confere o Id do pedido antes de enviar (falha local, sem chamar a Receita).
        buildEventoPedidoId({ chaveAcesso: key, tipoEvento: "101101" });
      } catch (error) {
        throw validationError(
          "dados_invalidos",
          sanitizeProviderText(error instanceof Error ? error.message : "") ||
            "O pedido de cancelamento não passou na validação.",
        );
      }
      const { status, json } = await call(
        "POST",
        `/nfse/${key}/eventos`,
        { pedidoRegistroEventoXmlGZipB64: gzipB64(signed) },
        "cancelamento",
      );
      if (status >= 200 && status < 300 && asString(json.eventoXmlGZipB64)) {
        return { state: "cancelled" };
      }
      if (status >= 200 && status < 300) {
        throw providerError(
          status,
          "unknown",
          "unknown",
          "resposta_ilegivel",
          "O Emissor Nacional respondeu sem confirmar o cancelamento. Consulte a nota.",
        );
      }
      // Evento de cancelamento já registrado (repetição após timeout): a nota está cancelada.
      if (status >= 400 && status < 500 && isAlreadyCancelled(json)) {
        return { state: "cancelled" };
      }
      throw failureForStatus(status, json);
    },

    async baixarDocumentos(ref: EmissorLookupRef): Promise<NfseDocuments | null> {
      const found = await lookup(ref);
      if (found.state !== "issued") return null;
      return { pdfBase64: found.note.pdfBase64, xmlBase64: found.note.xmlBase64 };
    },
  };

  return provider;
}
