/**
 * Notas fiscais (NFS-e): tipos, rótulos em português e conversões da tela.
 * A regra de quando emitir fica no banco (eva_nfse_sweep); aqui só se apresenta.
 */

export type NfseStatus = "PENDENTE" | "EMITIDA" | "ERRO" | "CANCELADA";

export const NFSE_STATUS_LABEL: Record<NfseStatus, string> = {
  PENDENTE: "Pendente",
  EMITIDA: "Emitida",
  ERRO: "Com erro",
  CANCELADA: "Cancelada",
};

export const NFSE_STATUS_TONE: Record<NfseStatus, "warning" | "success" | "danger" | "neutral"> = {
  PENDENTE: "warning",
  EMITIDA: "success",
  ERRO: "danger",
  CANCELADA: "neutral",
};

export const NFSE_REGIME_LABEL: Record<string, string> = {
  SIMPLES_NACIONAL: "Simples Nacional",
  MEI: "MEI",
  LUCRO_PRESUMIDO: "Lucro presumido",
  LUCRO_REAL: "Lucro real",
};

export type NfseInvoice = {
  id: string;
  status: NfseStatus;
  phase: string;
  amountCents: number;
  competenceDate: string | null;
  tomadorName: string | null;
  tomadorDocMasked: string | null;
  invoiceNumber: string | null;
  verificationCode: string | null;
  linkUrl: string | null;
  reasonCode: string | null;
  reasonMessage: string | null;
  attempts: number;
  issCents: number | null;
  provisionCents: number | null;
  ambiente: "HOMOLOGACAO" | "PRODUCAO";
  issuedAt: string | null;
  cancelledAt: string | null;
  createdAt: string | null;
  cancelRequested: boolean;
  hasPdf: boolean;
  hasXml: boolean;
  /** Chave de acesso de 50 números (Emissor Nacional). */
  accessKey: string | null;
};

export type NfseProvider = "BRASILNFE" | "EMISSOR_NACIONAL";

export const NFSE_PROVIDER_LABEL: Record<NfseProvider, string> = {
  BRASILNFE: "BrasilNFe (intermediária)",
  EMISSOR_NACIONAL: "Emissor Nacional (direto na Receita)",
};

export type NfseSettings = {
  cnpjPrestador: string;
  inscricaoMunicipal: string;
  itemListaServico: string;
  codigoCnae: string;
  codigoTributacaoMunicipio: string;
  municipioPrestacaoIbge: string;
  /** Alíquota de ISS em %, como o dono digita (ex.: "3,5"). */
  aliquotaIss: string;
  regimeTributario: string;
  serviceDescription: string;
  ambiente: "HOMOLOGACAO" | "PRODUCAO";
  serieRps: string;
  emitFrom: string;
  provider: NfseProvider;
  /** Código de tributação nacional, 6 números (Emissor Nacional). */
  codigoTributacaoNacional: string;
  /** NBS, 9 números (Emissor Nacional). */
  codigoNbs: string;
};

/** Situação do certificado A1 da empresa (sem o arquivo nem a senha). */
export type NfseCertificateStatus = {
  configured: boolean;
  subject: string | null;
  expiresAt: string | null;
  updatedAt: string | null;
};

export type NfseCertificateView =
  | { kind: "none" }
  | { kind: "waiting" }
  | { kind: "expired"; subject: string; expiresAt: string }
  | { kind: "expiring"; subject: string; expiresAt: string; daysLeft: number }
  | { kind: "ok"; subject: string; expiresAt: string; daysLeft: number };

export type NfseOverview = {
  flagEnabled: boolean;
  settingsReady: boolean;
  canManage: boolean;
  settings: NfseSettings;
  summary: {
    pendente: number;
    emitida: number;
    erro: number;
    cancelada: number;
    emittedCents: number;
  };
  invoices: NfseInvoice[];
};

type Json = Record<string, unknown>;
const obj = (value: unknown): Json =>
  value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Json) : {};
const text = (value: unknown): string => (typeof value === "string" ? value : "");
const num = (value: unknown): number =>
  typeof value === "number" && Number.isFinite(value) ? value : 0;
const nullableText = (value: unknown): string | null =>
  typeof value === "string" && value !== "" ? value : null;
const STATUSES = new Set<string>(["PENDENTE", "EMITIDA", "ERRO", "CANCELADA"]);

export const DEFAULT_SERVICE_DESCRIPTION =
  "Serviços de telemedicina: atendimento médico online, plano de assinatura.";

/** 300 -> "3", 350 -> "3,5". */
export function bpsToPercentText(bps: number | null | undefined): string {
  if (bps === null || bps === undefined || !Number.isFinite(bps)) return "";
  return String(bps / 100).replace(".", ",");
}

/** "3,5" -> 350; vazio ou inválido -> null. */
export function percentTextToBps(value: string): number | null {
  const clean = value.trim().replace("%", "").replace(",", ".");
  if (clean === "") return null;
  const parsed = Number(clean);
  if (!Number.isFinite(parsed) || parsed < 0) return null;
  return Math.round(parsed * 100);
}

export function normalizeNfseOverview(raw: unknown): NfseOverview {
  const data = obj(raw);
  const settings = obj(data.settings);
  const summary = obj(data.summary);
  const invoices = Array.isArray(data.invoices) ? data.invoices : [];
  return {
    flagEnabled: data.flagEnabled === true,
    settingsReady: data.settingsReady === true,
    canManage: data.canManage === true,
    settings: {
      cnpjPrestador: text(settings.cnpj_prestador),
      inscricaoMunicipal: text(settings.inscricao_municipal),
      itemListaServico: text(settings.item_lista_servico),
      codigoCnae: text(settings.codigo_cnae),
      codigoTributacaoMunicipio: text(settings.codigo_tributacao_municipio),
      municipioPrestacaoIbge: text(settings.municipio_prestacao_ibge),
      aliquotaIss: bpsToPercentText(
        typeof settings.aliquota_iss_bps === "number" ? settings.aliquota_iss_bps : null,
      ),
      regimeTributario: text(settings.regime_tributario),
      serviceDescription: text(settings.service_description) || DEFAULT_SERVICE_DESCRIPTION,
      ambiente: settings.ambiente === "PRODUCAO" ? "PRODUCAO" : "HOMOLOGACAO",
      serieRps: text(settings.serie_rps) || "A",
      emitFrom: text(settings.emit_from),
      provider: settings.provider === "EMISSOR_NACIONAL" ? "EMISSOR_NACIONAL" : "BRASILNFE",
      codigoTributacaoNacional: text(settings.codigo_tributacao_nacional),
      codigoNbs: text(settings.codigo_nbs),
    },
    summary: {
      pendente: num(summary.pendente),
      emitida: num(summary.emitida),
      erro: num(summary.erro),
      cancelada: num(summary.cancelada),
      emittedCents: num(summary.emittedCents),
    },
    invoices: invoices
      .map((item) => obj(item))
      .filter((item) => typeof item.id === "string" && STATUSES.has(text(item.status)))
      .map((item) => ({
        id: text(item.id),
        status: text(item.status) as NfseStatus,
        phase: text(item.phase),
        amountCents: num(item.amountCents),
        competenceDate: nullableText(item.competenceDate),
        tomadorName: nullableText(item.tomadorName),
        tomadorDocMasked: nullableText(item.tomadorDocMasked),
        invoiceNumber: nullableText(item.invoiceNumber),
        verificationCode: nullableText(item.verificationCode),
        linkUrl: nullableText(item.linkUrl),
        reasonCode: nullableText(item.reasonCode),
        reasonMessage: nullableText(item.reasonMessage),
        attempts: num(item.attempts),
        issCents: typeof item.issCents === "number" ? item.issCents : null,
        provisionCents: typeof item.provisionCents === "number" ? item.provisionCents : null,
        ambiente: item.ambiente === "PRODUCAO" ? "PRODUCAO" : "HOMOLOGACAO",
        issuedAt: nullableText(item.issuedAt),
        cancelledAt: nullableText(item.cancelledAt),
        createdAt: nullableText(item.createdAt),
        cancelRequested: item.cancelRequested === true,
        hasPdf: item.hasPdf === true,
        hasXml: item.hasXml === true,
        accessKey: nullableText(item.accessKey),
      })),
  };
}

/** Corpo de eva_nfse_settings_save. */
export function settingsToPayload(form: NfseSettings): Record<string, unknown> {
  return {
    cnpjPrestador: form.cnpjPrestador,
    inscricaoMunicipal: form.inscricaoMunicipal,
    itemListaServico: form.itemListaServico,
    codigoCnae: form.codigoCnae,
    codigoTributacaoMunicipio: form.codigoTributacaoMunicipio,
    municipioPrestacaoIbge: form.municipioPrestacaoIbge,
    aliquotaIssBps: percentTextToBps(form.aliquotaIss),
    regimeTributario: form.regimeTributario,
    serviceDescription: form.serviceDescription,
    ambiente: form.ambiente,
    serieRps: form.serieRps,
    emitFrom: form.emitFrom,
    provider: form.provider,
    codigoTributacaoNacional: digitsOrNull(form.codigoTributacaoNacional),
    codigoNbs: digitsOrNull(form.codigoNbs),
  };
}

function digitsOrNull(value: string): string | null {
  const digits = value.replace(/\D/g, "");
  return digits === "" ? null : digits;
}

/** O que ainda falta para a emissão poder começar, em português. */
export function missingSettings(form: NfseSettings): string[] {
  const missing: string[] = [];
  if (form.cnpjPrestador.replace(/\D/g, "").length !== 14) missing.push("CNPJ do prestador");
  if (!form.inscricaoMunicipal.trim()) missing.push("Inscrição municipal");
  if (!/^\d{4,6}$/.test(form.itemListaServico.replace(/\D/g, "")))
    missing.push("Código do serviço");
  if (form.codigoCnae.replace(/\D/g, "").length !== 7) missing.push("CNAE");
  if (form.municipioPrestacaoIbge.replace(/\D/g, "").length !== 7)
    missing.push("Município (código IBGE)");
  if (percentTextToBps(form.aliquotaIss) === null) missing.push("Alíquota de ISS");
  if (!form.regimeTributario) missing.push("Regime tributário");
  if (!form.emitFrom) missing.push("Data de início");
  if (form.provider === "EMISSOR_NACIONAL") {
    if (!isValidNationalSeries(form.serieRps)) missing.push("Série (só números)");
    if (!/^\d{6}$/.test(form.codigoTributacaoNacional.trim()))
      missing.push("Código de tributação nacional (6 números)");
    if (!/^\d{9}$/.test(form.codigoNbs.trim())) missing.push("NBS (9 números)");
  }
  return missing;
}

/** Converte base64 em arquivo para baixar. */
export function base64ToBlob(base64: string, mime: string): Blob {
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
  return new Blob([bytes], { type: mime });
}

/** Série da DPS no Emissor Nacional: só números, até 5 dígitos. */
export function isValidNationalSeries(value: string): boolean {
  return /^\d{1,5}$/.test(value.trim());
}

/** Chave de acesso formatada em blocos de 4 para leitura; devolve o texto cru se não tiver 50 números. */
export function formatAccessKey(key: string | null): string | null {
  if (!key) return null;
  return /^\d{50}$/.test(key) ? (key.match(/.{1,4}/g) ?? []).join(" ") : key;
}

export const NFSE_CERT_MAX_BYTES = 20 * 1024;
export const NFSE_CERT_WARN_DAYS = 30;

export function normalizeNfseCertificateStatus(raw: unknown): NfseCertificateStatus {
  const data = obj(raw);
  return {
    configured: data.configured === true,
    subject: nullableText(data.subject),
    expiresAt: nullableText(data.expiresAt),
    updatedAt: nullableText(data.updatedAt),
  };
}

/** Traduz o status do banco no que a tela mostra. `now` entra para o teste ser estável. */
export function describeCertificate(
  status: NfseCertificateStatus,
  now: Date = new Date(),
): NfseCertificateView {
  if (!status.configured) return { kind: "none" };
  if (!status.subject || !status.expiresAt) return { kind: "waiting" };
  const expires = new Date(status.expiresAt).getTime();
  if (!Number.isFinite(expires)) return { kind: "waiting" };
  const daysLeft = Math.floor((expires - now.getTime()) / 86_400_000);
  if (expires <= now.getTime())
    return { kind: "expired", subject: status.subject, expiresAt: status.expiresAt };
  return {
    kind: daysLeft < NFSE_CERT_WARN_DAYS ? "expiring" : "ok",
    subject: status.subject,
    expiresAt: status.expiresAt,
    daysLeft,
  };
}

/** Valida o envio do certificado antes de chamar o banco. Devolve a mensagem de erro ou null. */
export function validateCertificateUpload(
  file: { name: string; size: number } | null,
  password: string,
): string | null {
  if (!file) return "Escolha o arquivo do certificado (.pfx ou .p12).";
  if (!/\.(pfx|p12)$/i.test(file.name)) return "O arquivo precisa ser .pfx ou .p12.";
  if (file.size <= 0) return "O arquivo está vazio.";
  if (file.size > NFSE_CERT_MAX_BYTES)
    return "O arquivo é grande demais para um certificado A1 (máximo 20 KB).";
  if (!password) return "Digite a senha do certificado.";
  return null;
}

/** Converte bytes em base64 sem estourar a pilha. */
export function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  for (let index = 0; index < bytes.length; index += 0x8000)
    binary += String.fromCharCode(...bytes.subarray(index, index + 0x8000));
  return btoa(binary);
}
