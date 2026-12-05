/**
 * Worker da fila de NFS-e (BrasilNFe). Roda dentro de `eva-nfse-worker`, chamado só pelo
 * agendador interno.
 *
 * Fluxo de cada rodada: (1) `eva_nfse_sweep` enfileira pagamentos de cliente PAGANTE e vira
 * estorno em pedido de cancelamento; (2) `eva_nfse_claim` entrega as notas devidas; (3) cada
 * nota é emitida, consultada ou cancelada no provedor e o resultado volta por `eva_nfse_report`.
 *
 * Desligado por padrão: sem EVA_NFSE_WORKER_ENABLED=true ou sem BRASILNFE_TOKEN a rodada não
 * toca a fila nem o provedor. A flag do banco (eva.nfse_emission) também precisa estar ligada
 * para a varredura e o claim devolverem alguma coisa. O token vem só do ambiente e nunca é
 * gravado nem logado. O CPF/CNPJ do tomador chega do claim, vai direto ao provedor e não é
 * gravado nem logado. Uma resposta desconhecida do provedor leva a CONSULTAR antes de emitir
 * de novo, para nunca duplicar a nota.
 */
import { failureLogger } from "./failure-log.ts";
import {
  type BrasilNfeProvider,
  BrasilNfeProviderError,
  type NfseEnvironment,
  type NfseEmitInput,
  type NfseIssuedNote,
  type NfseRegime,
  createBrasilNfeProvider,
} from "./providers/brasilnfe.ts";

const fail = failureLogger("eva-nfse-worker");

type RpcResult = { data: unknown; error: { message: string; code?: string } | null };
export type NfseWorkerService = {
  rpc(name: string, args?: Record<string, unknown>): PromiseLike<RpcResult>;
};

export type NfseWorkerReceipt = {
  enabled: boolean;
  configured: boolean;
  enqueued: number;
  claimed: number;
  issued: number;
  waiting: number;
  retried: number;
  failed: number;
  cancelled: number;
  externalEffects: boolean;
};

const EMPTY: NfseWorkerReceipt = {
  enabled: false,
  configured: false,
  enqueued: 0,
  claimed: 0,
  issued: 0,
  waiting: 0,
  retried: 0,
  failed: 0,
  cancelled: 0,
  externalEffects: false,
};

export type NfseJob = {
  invoiceId: string;
  empresaId: string;
  operation: "EMITIR" | "CONSULTAR" | "CANCELAR";
  attempts: number;
  rpsNumber: number;
  serieRps: string;
  ambiente: NfseEnvironment;
  lotCode: string | null;
  invoiceNumber: string | null;
  amountCents: number;
  competenceDate: string;
  issueDate: string;
  cancelRequested: boolean;
  tomador: { document: string; name: string; email: string | null } | null;
  service: NfseEmitInput["service"] | null;
  /** Provedor da empresa (vem do claim; ausente = BRASILNFE). */
  provider?: string | null;
  accessKey?: string | null;
  dpsId?: string | null;
  emitente?: NfseEmitente | null;
};

export type NfseEmitente = {
  cnpj: string;
  inscricaoMunicipal: string | null;
  municipioIbge: string;
  regime: NfseRegime;
};

type Json = Record<string, unknown>;
const obj = (value: unknown): Json =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Json) : {};
const str = (value: unknown): string | null =>
  typeof value === "string" && value.trim() !== "" ? value.trim() : null;
const int = (value: unknown): number | null =>
  typeof value === "number" && Number.isSafeInteger(value) ? value : null;

/** Valida o JSON do claim. Devolve null se algo essencial faltar. */
export function parseNfseJob(raw: unknown): NfseJob | null {
  const j = obj(raw);
  const operation = j.operation;
  const ambiente = j.ambiente;
  const invoiceId = str(j.invoiceId);
  const empresaId = str(j.empresaId);
  const rpsNumber = int(j.rpsNumber);
  const amountCents = int(j.amountCents);
  const competenceDate = str(j.competenceDate);
  const issueDate = str(j.issueDate);
  if (
    !invoiceId ||
    !empresaId ||
    rpsNumber === null ||
    amountCents === null ||
    !competenceDate ||
    !issueDate ||
    (operation !== "EMITIR" && operation !== "CONSULTAR" && operation !== "CANCELAR") ||
    (ambiente !== "HOMOLOGACAO" && ambiente !== "PRODUCAO")
  ) {
    return null;
  }
  const t = obj(j.tomador);
  const s = obj(j.service);
  const regime = s.regime;
  const service =
    str(s.description) &&
    str(s.itemListaServico) &&
    str(s.cnae) &&
    str(s.municipioPrestacaoIbge) &&
    int(s.aliquotaIssBps) !== null &&
    (regime === "SIMPLES_NACIONAL" ||
      regime === "MEI" ||
      regime === "LUCRO_PRESUMIDO" ||
      regime === "LUCRO_REAL")
      ? {
          description: str(s.description)!,
          itemListaServico: str(s.itemListaServico)!,
          cnae: str(s.cnae)!,
          codTributacaoMunicipio: str(s.codTributacaoMunicipio),
          municipioPrestacaoIbge: str(s.municipioPrestacaoIbge)!,
          aliquotaIssBps: int(s.aliquotaIssBps)!,
          regime: regime as NfseRegime,
          codigoTributacaoNacional: str(s.codigoTributacaoNacional),
          codigoNbs: str(s.codigoNbs),
        }
      : null;
  const e = obj(j.emitente);
  const emitenteRegime = e.regime;
  const emitente =
    str(e.cnpj) &&
    str(e.municipioIbge) &&
    (emitenteRegime === "SIMPLES_NACIONAL" ||
      emitenteRegime === "MEI" ||
      emitenteRegime === "LUCRO_PRESUMIDO" ||
      emitenteRegime === "LUCRO_REAL")
      ? {
          cnpj: str(e.cnpj)!.replace(/\D/g, ""),
          inscricaoMunicipal: str(e.inscricaoMunicipal),
          municipioIbge: str(e.municipioIbge)!,
          regime: emitenteRegime as NfseRegime,
        }
      : null;
  return {
    invoiceId,
    empresaId,
    operation,
    attempts: int(j.attempts) ?? 1,
    rpsNumber,
    serieRps: str(j.serieRps) ?? "A",
    ambiente,
    lotCode: str(j.lotCode),
    invoiceNumber: str(j.invoiceNumber),
    amountCents,
    competenceDate,
    issueDate,
    cancelRequested: j.cancelRequested === true,
    tomador: Object.keys(t).length
      ? {
          document: typeof t.document === "string" ? t.document.replace(/\D/g, "") : "",
          name: str(t.name) ?? "",
          email: str(t.email),
        }
      : null,
    service,
    provider: str(j.provider),
    accessKey: str(j.accessKey),
    dpsId: str(j.dpsId),
    emitente,
  };
}

/** CPF (11) ou CNPJ (14) com os dígitos verificadores corretos. */
export function isValidTaxDocument(digits: string): boolean {
  if (!/^\d+$/.test(digits) || /^(\d)\1+$/.test(digits)) return false;
  const check = (base: string, weights: number[]) => {
    const sum = base.split("").reduce((acc, d, i) => acc + Number(d) * weights[i], 0);
    const rest = sum % 11;
    return rest < 2 ? 0 : 11 - rest;
  };
  if (digits.length === 11) {
    const d1 = check(digits.slice(0, 9), [10, 9, 8, 7, 6, 5, 4, 3, 2]);
    const d2 = check(digits.slice(0, 10), [11, 10, 9, 8, 7, 6, 5, 4, 3, 2]);
    return d1 === Number(digits[9]) && d2 === Number(digits[10]);
  }
  if (digits.length === 14) {
    const d1 = check(digits.slice(0, 12), [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]);
    const d2 = check(digits.slice(0, 13), [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]);
    return d1 === Number(digits[12]) && d2 === Number(digits[13]);
  }
  return false;
}

type Outcome = { outcome: string; data: Json };

const issuedData = (note: NfseIssuedNote): Json => ({
  invoiceNumber: note.number,
  verificationCode: note.verificationCode,
  lotCode: note.lotCode,
  issCents: note.issCents,
  pdfBase64: note.pdfBase64,
  xmlBase64: note.xmlBase64,
  // Só o Emissor Nacional preenche; a BrasilNFe não envia estes campos.
  ...(note.accessKey ? { accessKey: note.accessKey } : {}),
  ...(note.dpsId ? { dpsId: note.dpsId } : {}),
});

const lookupRef = (job: NfseJob) => ({
  rpsNumber: job.rpsNumber,
  lotCode: job.lotCode,
  // Emissor Nacional sem chave consulta pelo id da DPS, montado com a série e o número.
  serieRps: job.serieRps,
  ...(job.accessKey ? { accessKey: job.accessKey } : {}),
  // Id da DPS gravado no claim antes do envio: a consulta usa ele, não um recalculado.
  ...(job.dpsId ? { dpsId: job.dpsId } : {}),
});

function fromProviderError(error: unknown, operation: NfseJob["operation"]): Outcome {
  const cancelling = operation === "CANCELAR";
  if (!(error instanceof BrasilNfeProviderError)) {
    // Erro fora do provedor (rede, resposta ilegível) pode vir depois do envio: a nota pode ter
    // saído. Na emissão vira UNKNOWN, que consulta antes de emitir de novo.
    return {
      outcome: cancelling ? "CANCEL_PENDING" : operation === "EMITIR" ? "UNKNOWN" : "RETRY",
      data: {
        reasonCode: "erro_inesperado",
        reasonMessage: "Erro inesperado ao falar com o provedor.",
      },
    };
  }
  const data = { reasonCode: error.code, reasonMessage: error.safeMessage };
  if (error.outcome === "rejected" && error.category !== "authentication") {
    return { outcome: "FAILED", data };
  }
  if (cancelling) return { outcome: "CANCEL_PENDING", data };
  return { outcome: error.outcome === "unknown" ? "UNKNOWN" : "RETRY", data };
}

/** Executa a operação de uma nota e diz o que reportar. Nunca lança. */
export async function runNfseJob(job: NfseJob, provider: BrasilNfeProvider): Promise<Outcome> {
  try {
    if (job.operation === "EMITIR") {
      const tomador = job.tomador;
      if (!tomador || !isValidTaxDocument(tomador.document) || !tomador.name) {
        return {
          outcome: "FAILED",
          data: {
            reasonCode: "tomador_sem_documento",
            reasonMessage:
              "O cadastro do cliente não tem CPF ou CNPJ válido. Corrija o cadastro e use Reemitir.",
          },
        };
      }
      if (!job.service) {
        return {
          outcome: "FAILED",
          data: {
            reasonCode: "configuracao_incompleta",
            reasonMessage: "A configuração fiscal da empresa está incompleta.",
          },
        };
      }
      const result = await provider.emitir({
        environment: job.ambiente,
        rpsNumber: job.rpsNumber,
        serieRps: job.serieRps,
        internalId: job.invoiceId,
        issueDate: job.issueDate,
        competenceDate: job.competenceDate,
        // O envio de e-mail ao cliente é um efeito externo à parte: fica desligado.
        sendEmail: false,
        amountCents: job.amountCents,
        tomador,
        service: job.service,
      });
      return result.state === "issued"
        ? { outcome: "ISSUED", data: issuedData(result.note) }
        : { outcome: "AWAITING", data: { lotCode: result.lotCode, protocol: result.protocol } };
    }

    if (job.operation === "CONSULTAR") {
      const found = await provider.consultar(lookupRef(job));
      if (found.state === "issued") {
        return found.note.cancelled
          ? { outcome: "CANCELLED", data: {} }
          : { outcome: "ISSUED", data: issuedData(found.note) };
      }
      if (found.state === "processing") {
        return { outcome: "AWAITING", data: { lotCode: found.lotCode, protocol: found.protocol } };
      }
      return { outcome: "NOT_FOUND", data: {} };
    }

    // CANCELAR: confere antes, para não cancelar duas vezes.
    const current = await provider.consultar(lookupRef(job));
    if (current.state === "issued" && current.note.cancelled) {
      return { outcome: "CANCELLED", data: {} };
    }
    const number = job.invoiceNumber ?? (current.state === "issued" ? current.note.number : null);
    if (!number) return { outcome: "NOT_FOUND", data: {} };
    const result = await provider.cancelar({
      environment: job.ambiente,
      invoiceNumber: number,
      reason: "Pagamento estornado ou cancelado no Asaas.",
      rpsNumber: job.rpsNumber,
      accessKey:
        job.accessKey ?? (current.state === "issued" ? (current.note.accessKey ?? null) : null),
    });
    return result.state === "cancelled"
      ? { outcome: "CANCELLED", data: {} }
      : { outcome: "CANCEL_PENDING", data: { reasonCode: "cancelamento_em_andamento" } };
  } catch (error) {
    return fromProviderError(error, job.operation);
  }
}

export async function runNfseWorker(input: {
  service: NfseWorkerService;
  env: (name: string) => string | undefined;
  /** Injetável nos testes; em produção sai de BRASILNFE_TOKEN. */
  provider?: BrasilNfeProvider;
  limit?: number;
}): Promise<NfseWorkerReceipt> {
  if (input.env("EVA_NFSE_WORKER_ENABLED") !== "true") return { ...EMPTY };
  let provider = input.provider;
  if (!provider) {
    const token = input.env("BRASILNFE_TOKEN")?.trim();
    if (!token) {
      fail("nfse_worker_not_configured", "brasilnfe_token_missing", {
        message:
          "O worker de notas fiscais está ligado, mas falta o segredo BRASILNFE_TOKEN na Edge. Nenhuma nota foi processada.",
      });
      return { ...EMPTY, enabled: true };
    }
    provider = createBrasilNfeProvider({ token });
  }
  const receipt: NfseWorkerReceipt = { ...EMPTY, enabled: true, configured: true };

  const sweep = await input.service.rpc("eva_nfse_sweep", { p_limit: 50 });
  if (sweep.error) {
    fail("nfse_sweep_failed", "sweep_rpc_error", {
      message: "Não consegui varrer os pagamentos para enfileirar notas fiscais.",
      context: { code: sweep.error.code ?? "unknown" },
    });
  } else {
    receipt.enqueued = int(obj(sweep.data).enqueued) ?? 0;
  }

  const claim = await input.service.rpc("eva_nfse_claim", { p_limit: input.limit ?? 10 });
  if (claim.error) {
    fail("nfse_claim_failed", "claim_rpc_error", {
      message: "Não consegui pegar as notas fiscais pendentes da fila.",
      context: { code: claim.error.code ?? "unknown" },
    });
    return receipt;
  }
  const jobs = Array.isArray(claim.data) ? claim.data : [];
  for (const raw of jobs) {
    const job = parseNfseJob(raw);
    if (!job) {
      fail("nfse_job_invalid", "claim_shape_invalid", {
        message: "Uma nota da fila veio sem os dados mínimos e foi ignorada nesta rodada.",
      });
      continue;
    }
    receipt.claimed += 1;
    const result = await runNfseJob(job, provider);
    // Chamou o provedor (emitir, consultar ou cancelar): há efeito externo.
    receipt.externalEffects = true;
    const report = await input.service.rpc("eva_nfse_report", {
      p_invoice_id: job.invoiceId,
      p_outcome: result.outcome,
      p_data: result.data,
    });
    if (report.error) {
      fail("nfse_report_failed", "report_rpc_error", {
        message:
          "Falei com o provedor de notas, mas não consegui gravar o resultado. A nota volta à fila em 10 minutos e será consultada antes de emitir de novo.",
        context: { invoice_id: job.invoiceId, operation: job.operation },
      });
      continue;
    }
    if (result.outcome === "ISSUED") receipt.issued += 1;
    else if (result.outcome === "CANCELLED") receipt.cancelled += 1;
    else if (result.outcome === "FAILED") {
      receipt.failed += 1;
      fail("nfse_job_rejected", String(result.data.reasonCode ?? "recusada"), {
        message: "O provedor recusou a nota fiscal. O motivo ficou na tela de Notas fiscais.",
        context: { invoice_id: job.invoiceId, operation: job.operation, attempt: job.attempts },
      });
    } else if (result.outcome === "RETRY" || result.outcome === "CANCEL_PENDING") {
      receipt.retried += 1;
      fail("nfse_job_retry", String(result.data.reasonCode ?? "tentar_depois"), {
        message: "A nota fiscal não saiu agora e a fila vai tentar de novo mais tarde.",
        context: { invoice_id: job.invoiceId, operation: job.operation, attempt: job.attempts },
      });
    } else receipt.waiting += 1;
  }
  return receipt;
}
