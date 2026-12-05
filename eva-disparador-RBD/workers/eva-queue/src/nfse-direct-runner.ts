/**
 * Rodada da fila de NFS-e do provedor EMISSOR_NACIONAL (direto na Receita). Roda no worker Bun.
 *
 * Fluxo: `eva_nfse_sweep` → `eva_nfse_claim(p_provider => 'EMISSOR_NACIONAL')` → agrupa por
 * empresa → `eva_nfse_certificate_runtime` (uma vez por empresa por rodada) → `loadA1` →
 * `eva_nfse_certificate_report` → provedor → `runNfseJob` → `eva_nfse_report`.
 *
 * Desligado por padrão: sem EVA_NFSE_DIRECT_ENABLED=true nada acontece. O certificado A1 (pfx e
 * senha) vive só em memória durante a rodada: nunca é logado, gravado nem devolvido. Certificado
 * ruim ou vencido derruba a nota para FAILED sem chamar a Receita. O provedor e o leitor do
 * certificado chegam por fábrica injetada; este arquivo não importa o provedor.
 */
import { failureLogger } from "../../../supabase/functions/_shared/failure-log";
import {
  parseNfseJob,
  runNfseJob,
  type NfseEmitente,
  type NfseJob,
  type NfseWorkerReceipt,
  type NfseWorkerService,
} from "../../../supabase/functions/_shared/nfse-worker";
import type {
  BrasilNfeProvider,
  NfseEnvironment,
} from "../../../supabase/functions/_shared/providers/brasilnfe";

const fail = failureLogger("eva-nfse-direct");

export type NfseDirectCertificate = { keyPem: string; certPem: string };

export type NfseDirectDeps = {
  /** Cliente Supabase com service_role do worker (só precisa de `rpc`). */
  db: NfseWorkerService;
  env: (name: string) => string | undefined;
  createProvider: (input: {
    ambiente: NfseEnvironment;
    certificate: NfseDirectCertificate;
    emitente: NfseEmitente;
  }) => BrasilNfeProvider;
  loadA1: (
    pfxBase64: string,
    password: string,
  ) => { keyPem: string; certPem: string; subject: string; expiresOn: Date };
  limit?: number;
  /** Relógio injetável nos testes. */
  now?: () => Date;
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

type Json = Record<string, unknown>;
const obj = (value: unknown): Json =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Json) : {};

type CertState =
  | { ok: true; certificate: NfseDirectCertificate }
  | { ok: false; reasonCode: string; reasonMessage: string }
  // Falha passageira ao buscar o certificado: as notas ficam como estão e voltam na fila.
  | { ok: "skip" };

const CERT_INVALID: CertState = {
  ok: false,
  reasonCode: "certificado_invalido",
  reasonMessage:
    "O certificado digital da empresa não pôde ser lido (arquivo ou senha incorretos). Envie o certificado de novo em Notas fiscais.",
};
const CERT_MISSING: CertState = {
  ok: false,
  reasonCode: "certificado_invalido",
  reasonMessage:
    "A empresa não tem certificado digital cadastrado. Envie o certificado em Notas fiscais.",
};
const CERT_EXPIRED: CertState = {
  ok: false,
  reasonCode: "certificado_expirado",
  reasonMessage:
    "O certificado digital da empresa venceu. Envie um certificado válido em Notas fiscais.",
};

/** Carrega o certificado de uma empresa. Nunca lança nem devolve segredo em mensagem. */
async function loadCertificate(deps: NfseDirectDeps, empresaId: string): Promise<CertState> {
  const runtime = await deps.db.rpc("eva_nfse_certificate_runtime", { p_empresa_id: empresaId });
  if (runtime.error) {
    fail("nfse_direct_certificate_unavailable", "certificate_runtime_rpc_error", {
      message:
        "Não consegui buscar o certificado da empresa. As notas ficam para a próxima rodada.",
      context: { code: runtime.error.code ?? "unknown" },
    });
    return { ok: "skip" };
  }
  const data = obj(runtime.data);
  const pfxBase64 = typeof data.pfxBase64 === "string" ? data.pfxBase64 : "";
  const password = typeof data.password === "string" ? data.password : "";
  if (!pfxBase64 || !password) return CERT_MISSING;

  let loaded: ReturnType<NfseDirectDeps["loadA1"]>;
  try {
    loaded = deps.loadA1(pfxBase64, password);
  } catch {
    return CERT_INVALID;
  }
  const now = (deps.now ?? (() => new Date()))();
  const expired =
    !(loaded.expiresOn instanceof Date) || loaded.expiresOn.getTime() <= now.getTime();

  // Só titular e validade vão para o banco (para a tela); nada do conteúdo do pfx.
  const reported = await deps.db.rpc("eva_nfse_certificate_report", {
    p_empresa_id: empresaId,
    p_subject: loaded.subject,
    p_expires_at: loaded.expiresOn instanceof Date ? loaded.expiresOn.toISOString() : null,
  });
  if (reported.error) {
    fail("nfse_direct_certificate_report_failed", "certificate_report_rpc_error", {
      message: "Não consegui gravar titular e validade do certificado da empresa.",
      context: { code: reported.error.code ?? "unknown" },
    });
  }
  if (expired) return CERT_EXPIRED;
  return { ok: true, certificate: { keyPem: loaded.keyPem, certPem: loaded.certPem } };
}

export async function runNfseDirectTick(deps: NfseDirectDeps): Promise<NfseWorkerReceipt> {
  if (deps.env("EVA_NFSE_DIRECT_ENABLED") !== "true") return { ...EMPTY };
  const receipt: NfseWorkerReceipt = { ...EMPTY, enabled: true, configured: true };

  const sweep = await deps.db.rpc("eva_nfse_sweep", { p_limit: 50 });
  if (sweep.error) {
    fail("nfse_sweep_failed", "sweep_rpc_error", {
      message: "Não consegui varrer os pagamentos para enfileirar notas fiscais.",
      context: { code: sweep.error.code ?? "unknown" },
    });
  } else {
    const enqueued = obj(sweep.data).enqueued;
    receipt.enqueued =
      typeof enqueued === "number" && Number.isSafeInteger(enqueued) ? enqueued : 0;
  }

  const claim = await deps.db.rpc("eva_nfse_claim", {
    p_limit: deps.limit ?? 10,
    p_provider: "EMISSOR_NACIONAL",
  });
  if (claim.error) {
    fail("nfse_claim_failed", "claim_rpc_error", {
      message: "Não consegui pegar as notas fiscais pendentes da fila.",
      context: { code: claim.error.code ?? "unknown" },
    });
    return receipt;
  }

  const byCompany = new Map<string, NfseJob[]>();
  for (const raw of Array.isArray(claim.data) ? claim.data : []) {
    const job = parseNfseJob(raw);
    if (!job) {
      fail("nfse_job_invalid", "claim_shape_invalid", {
        message: "Uma nota da fila veio sem os dados mínimos e foi ignorada nesta rodada.",
      });
      continue;
    }
    receipt.claimed += 1;
    const list = byCompany.get(job.empresaId);
    if (list) list.push(job);
    else byCompany.set(job.empresaId, [job]);
  }

  const settle = async (job: NfseJob, outcome: string, data: Json) => {
    const report = await deps.db.rpc("eva_nfse_report", {
      p_invoice_id: job.invoiceId,
      p_outcome: outcome,
      p_data: data,
    });
    if (report.error) {
      fail("nfse_report_failed", "report_rpc_error", {
        message:
          "Falei com a Receita, mas não consegui gravar o resultado. A nota volta à fila e será consultada antes de emitir de novo.",
        context: { invoice_id: job.invoiceId, operation: job.operation },
      });
      return;
    }
    if (outcome === "ISSUED") receipt.issued += 1;
    else if (outcome === "CANCELLED") receipt.cancelled += 1;
    else if (outcome === "FAILED") {
      receipt.failed += 1;
      fail("nfse_job_rejected", String(data.reasonCode ?? "recusada"), {
        message: "A nota fiscal foi recusada. O motivo ficou na tela de Notas fiscais.",
        context: { invoice_id: job.invoiceId, operation: job.operation, attempt: job.attempts },
      });
    } else if (outcome === "RETRY" || outcome === "CANCEL_PENDING") {
      receipt.retried += 1;
      fail("nfse_job_retry", String(data.reasonCode ?? "tentar_depois"), {
        message: "A nota fiscal não saiu agora e a fila vai tentar de novo mais tarde.",
        context: { invoice_id: job.invoiceId, operation: job.operation, attempt: job.attempts },
      });
    } else receipt.waiting += 1;
  };

  for (const [empresaId, jobs] of byCompany) {
    const cert = await loadCertificate(deps, empresaId);
    if (cert.ok === "skip") continue;
    const providers = new Map<string, BrasilNfeProvider>();
    for (const job of jobs) {
      if (!cert.ok) {
        // Sem certificado utilizável só a emissão é recusada de vez. Consultar não fala com a
        // Receita (RETRY, sem perder a nota que talvez já saiu); cancelar fica pendente.
        const outcome =
          job.operation === "EMITIR"
            ? "FAILED"
            : job.operation === "CANCELAR"
              ? "CANCEL_PENDING"
              : "RETRY";
        await settle(job, outcome, {
          reasonCode: cert.reasonCode,
          reasonMessage: cert.reasonMessage,
        });
        continue;
      }
      if (!job.emitente) {
        await settle(job, "FAILED", {
          reasonCode: "configuracao_incompleta",
          reasonMessage: "A configuração fiscal da empresa está incompleta.",
        });
        continue;
      }
      const key = `${job.ambiente}:${job.emitente.cnpj}`;
      let provider = providers.get(key);
      if (!provider) {
        provider = deps.createProvider({
          ambiente: job.ambiente,
          certificate: cert.certificate,
          emitente: job.emitente,
        });
        providers.set(key, provider);
      }
      const result = await runNfseJob(job, provider);
      // Chamou a Receita (emitir, consultar ou cancelar): há efeito externo.
      receipt.externalEffects = true;
      await settle(job, result.outcome, result.data);
    }
  }
  return receipt;
}
