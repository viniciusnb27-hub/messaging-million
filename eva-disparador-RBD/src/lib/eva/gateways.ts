// Integrações → Gateways (/integracoes/gateways): gateway de pagamento por empresa/CNPJ.
// A configuração é a conta de cobrança (private.eva_billing_accounts): provedor, ambiente,
// status e o nome do segredo no Vault. Regras no banco (eva_gateway_contas,
// eva_gateway_token_save, eva_billing_account_upsert); aqui só lemos o JSON com cuidado,
// geramos o nome do segredo no prefixo reservado e traduzimos códigos para português.
// O token nunca volta para a tela: só data, quem e os 4 últimos caracteres.
import { evaRpc } from "@/integrations/supabase/rpc";
import { rec, str } from "@/lib/eva/json-parse";

export { formatDateTime } from "@/lib/eva/ads-integrations";

export const GATEWAY_FLAG = "eva.gateway_por_empresa";

/** Dona da conta Asaas padrão (a de hoje): MobiMedical, CNPJ 67.043.320/0001-08. Não é a EVA. */
export const DEFAULT_ACCOUNT_OWNER_CNPJ = "67043320000108";

export function isDefaultAccountOwner(empresa: Pick<GatewayEmpresa, "legalIdentity">) {
  return empresa.legalIdentity?.cnpj === DEFAULT_ACCOUNT_OWNER_CNPJ;
}

export type GatewayEnvironment = "sandbox" | "production";
export type GatewayAccount = {
  id: string;
  gateway: string;
  environment: GatewayEnvironment;
  status: "draft" | "active" | "suspended" | "closed";
  legalName: string;
  legalDocument: string | null;
  accountRef: string | null;
  updatedAt: string | null;
  /** Vem de webhookTokenConfigured (a RPC só diz se existe; nunca o valor nem o hash). */
  webhookTokenConfigured: boolean;
  secret: { last4: string; setAt: string | null; setBy: string | null } | null;
};
export type GatewayEmpresa = {
  id: string;
  name: string;
  slug: string;
  gatewayFlag: boolean;
  legalIdentity: { cnpj: string; legalName: string } | null;
  accounts: GatewayAccount[];
};
export type GatewayProvider = { code: string; name: string; enabled: boolean };
export type GatewayContas = {
  generatedAt: string | null;
  providers: GatewayProvider[];
  empresas: GatewayEmpresa[];
};

export const STATUS_LABEL: Record<GatewayAccount["status"], string> = {
  draft: "Rascunho",
  active: "Ativa",
  suspended: "Suspensa",
  closed: "Encerrada",
};
export const ENVIRONMENT_LABEL: Record<GatewayEnvironment, string> = {
  sandbox: "Sandbox (teste)",
  production: "Produção",
};

const MESSAGES: Record<string, string> = {
  gateway_diretoria_required: "Só a Diretoria cadastra gateways.",
  gateway_por_empresa_disabled: "Gateway por empresa está desligado nesta empresa.",
  gateway_reason_required: "Escreva o motivo (5 a 300 caracteres).",
  gateway_token_invalid: "Token inválido: cole o valor inteiro, sem espaços.",
  gateway_account_not_found: "Conta de cobrança não encontrada.",
  gateway_account_closed: "Conta encerrada não recebe token.",
  gateway_secret_name_reserved:
    "Esta conta usa um segredo antigo; cadastre uma conta nova por esta tela.",
  eva_billing_account_owner_required: "Só o dono cadastra contas de cobrança.",
  eva_billing_account_invalid_payload: "Confira os campos da conta.",
  eva_billing_account_provider_disabled: "Este provedor está desligado; a conta fica em rascunho.",
  eva_billing_account_vault_name_invalid:
    "Conta de cliente precisa do cofre próprio (eva_gateway/).",
  eva_billing_account_secret_name_locked: "Com token salvo, o nome do segredo não muda.",
  gateway_secret_shared: "Este segredo já é de outra conta; cadastre uma conta nova.",
  eva_billing_account_legal_identity_mismatch:
    "O CNPJ da conta não bate com o CNPJ confirmado da empresa.",
  eva_billing_account_owner_kind_conflict:
    "Esta empresa já tem conta de outro tipo (plataforma × cliente).",
};

export function gatewayMessage(code: string | null) {
  return (code && MESSAGES[code]) || "Não foi possível concluir agora.";
}

export function onlyDigits(value: string) {
  return value.replace(/\D/g, "");
}

export function cnpjIsValid(value: string) {
  const cnpj = onlyDigits(value);
  if (!/^\d{14}$/.test(cnpj) || /^(\d)\1{13}$/.test(cnpj)) return false;
  const digit = (size: number) => {
    const weights =
      size === 12 ? [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2] : [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];
    const sum = weights.reduce((total, weight, index) => total + Number(cnpj[index]) * weight, 0);
    return sum % 11 < 2 ? 0 : 11 - (sum % 11);
  };
  return digit(12) === Number(cnpj[12]) && digit(13) === Number(cnpj[13]);
}

export function validateReason(reason: string) {
  const size = reason.trim().length;
  return size < 5 || size > 300 ? MESSAGES.gateway_reason_required : null;
}

export function validateToken(token: string) {
  const value = token.trim();
  return value.length < 8 || value.length > 4096 || /\s/.test(value)
    ? MESSAGES.gateway_token_invalid
    : null;
}

/** Paglog entra com e-mail e senha (não token): confere antes de montar a credencial. */
export function validatePaglogCredential(email: string, password: string) {
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim())) return "Digite um e-mail válido.";
  if (password.length < 6 || password.length > 512) return "Digite a senha da conta.";
  return null;
}

/**
 * Credencial da Paglog para eva_gateway_token_save: JSON {"password":...,"email":...}. A senha vem
 * primeiro porque a RPC guarda os 4 últimos caracteres do texto; assim eles são do e-mail, nunca da
 * senha. A RPC recusa espaço no valor; num JSON compacto ele só aparece dentro de texto, então vira
 * \u0020 (mesmo valor ao ler o JSON).
 */
export function buildPaglogCredential(email: string, password: string) {
  return JSON.stringify({ password, email: email.trim() }).replace(/ /g, "\\u0020");
}

// ── Stark e C6: credencial composta ──────────────────────────────────────────────────────
// Contrato do segredo no cofre (lido pelos adaptadores): JSON compacto, uma chave por campo.
//   stark: { privateKey, accessId }                           (privateKey = PEM; accessId = "project/<id>")
//   c6:    { clientId, clientSecret, certificate, privateKey } (certificate e privateKey = PEM)
// O PEM segue com as quebras de linha escapadas do JSON. A RPC recusa espaço e o cofre guarda tudo
// num valor só: o espaço vira o escape Unicode do espaço (mesmo valor ao ler o JSON). Os campos secretos vão antes do
// identificador, e a RPC guarda como "final" a impressão digital do valor, nunca um pedaço dele.
export const STARK_CODE = "stark";
export const C6_CODE = "c6";
export const COMPOSITE_ADAPTER_LABEL = "Adaptador aguardando o sandbox";

export type CredentialField = {
  key: string;
  label: string;
  kind: "text" | "password" | "pem";
  /** Só para pem: tipo que precisa aparecer no cabeçalho do arquivo. */
  pemKind?: "CERTIFICATE" | "PRIVATE KEY" | "EC PRIVATE KEY";
  /** Só para text: formato que o adaptador aceita. */
  pattern?: RegExp;
  /** Só com pattern: como o valor deve ser, sem repetir o que foi digitado. */
  hint?: string;
};
export type CompositeGateway = { code: string; name: string; fields: CredentialField[] };

export const COMPOSITE_GATEWAYS: readonly CompositeGateway[] = [
  {
    code: STARK_CODE,
    name: "Stark",
    fields: [
      {
        key: "privateKey",
        label: "Chave privada (arquivo)",
        kind: "pem",
        pemKind: "EC PRIVATE KEY",
      },
      {
        key: "accessId",
        label: "ID de acesso",
        kind: "text",
        pattern: /^(project\/\d+|organization\/\d+\/workspace\/\d+)$/,
        hint: "use project/<id> ou organization/<id>/workspace/<id>",
      },
    ],
  },
  {
    code: C6_CODE,
    name: "C6",
    fields: [
      { key: "clientId", label: "ID do cliente", kind: "text" },
      { key: "clientSecret", label: "Segredo do cliente", kind: "password" },
      { key: "certificate", label: "Certificado (arquivo)", kind: "pem", pemKind: "CERTIFICATE" },
      { key: "privateKey", label: "Chave privada (arquivo)", kind: "pem", pemKind: "PRIVATE KEY" },
    ],
  },
];

export const compositeGateway = (code: string | null | undefined) =>
  COMPOSITE_GATEWAYS.find((item) => item.code === code) ?? null;

/** Na Stark o `account_ref` é o workspace, a conta bancária: não é o ID de acesso da credencial. */
export const accountRefLabel = (code: string) =>
  code === STARK_CODE ? "ID do workspace na Stark" : "Identificador da conta no provedor";

export type CredentialValues = Record<string, string>;
const COMPOSITE_MAX = 16384;
const PEM_MAX = 8000;

const normalizePem = (value: string) => value.replace(/\r\n?/g, "\n").trim();

function validateCredentialField(field: CredentialField, raw: string): string | null {
  if (field.kind === "pem") {
    const pem = normalizePem(raw);
    const kind = field.pemKind ?? "";
    const shape = new RegExp(
      `^-----BEGIN [A-Z0-9 ]*${kind}-----\\n[A-Za-z0-9+/=\\n]+\\n-----END [A-Z0-9 ]*${kind}-----$`,
    );
    return pem.length <= PEM_MAX && shape.test(pem)
      ? null
      : `${field.label}: envie o arquivo PEM completo.`;
  }
  const value = raw.trim();
  if (field.pattern && !field.pattern.test(value)) return `${field.label}: ${field.hint}.`;
  return /^\S{1,256}$/.test(value) && (field.kind === "text" || value.length >= 6)
    ? null
    : `${field.label}: confira o valor, sem espaços.`;
}

/** Segredo para eva_gateway_token_save, no contrato acima. Chamar só depois de validar. */
export function buildCompositeCredential(code: string, values: CredentialValues) {
  const gateway = compositeGateway(code);
  if (!gateway) throw new Error("Provedor sem credencial composta.");
  const ordered = [...gateway.fields].sort(
    (a, b) => Number(a.kind === "text") - Number(b.kind === "text"),
  );
  const body: Record<string, string> = {};
  for (const field of ordered) {
    const raw = values[field.key] ?? "";
    body[field.key] = field.kind === "pem" ? normalizePem(raw) : raw.trim();
  }
  return JSON.stringify(body).replace(/ /g, "\\u0020");
}

/** Confere os campos sem nunca repetir o valor na mensagem. */
export function validateCompositeCredential(code: string, values: CredentialValues) {
  const gateway = compositeGateway(code);
  if (!gateway) return "Provedor sem credencial composta.";
  for (const field of gateway.fields) {
    const problem = validateCredentialField(field, values[field.key] ?? "");
    if (problem) return problem;
  }
  const built = buildCompositeCredential(code, values);
  return built.length > COMPOSITE_MAX || /\s/.test(built)
    ? "Credencial grande demais ou com caracteres inválidos: confira os arquivos."
    : null;
}

/** Nome do segredo no prefixo reservado (a RPC de token só grava em eva_gateway/). */
export function vaultNameFor(
  gateway: string,
  environment: GatewayEnvironment,
  empresaId: string,
  suffix = crypto.randomUUID().slice(0, 8),
) {
  return `eva_gateway/${gateway}/${environment}/${empresaId.toLowerCase()}-${suffix}`;
}

export async function sha256Hex(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export const PAGLOG_CODE = "paglog";
/** O adapter da Paglog lança PaglogBlockedError até a documentação e o sandbox oficiais. */
export const PAGLOG_ADAPTER_LABEL = "Adapter aguardando sandbox";

/** Provedor desligado (ou fora do catálogo): a conta nunca aparece como ativa. */
export function isProviderEnabled(providers: GatewayProvider[], code: string) {
  return providers.some((p) => p.code === code && p.enabled);
}

/**
 * Endereço do webhook da Paglog para a conta (sem token; ele vai no cabeçalho, não na URL).
 * Base: VITE_SUPABASE_URL. Sem base ou sem account_ref devolve null (a tela avisa).
 */
export function paglogWebhookUrl(accountRef: string | null, baseUrl?: string) {
  const base = (baseUrl ?? (import.meta.env.VITE_SUPABASE_URL as string | undefined) ?? "")
    .trim()
    .replace(/\/+$/, "");
  const ref = accountRef?.trim();
  if (!base || !ref) return null;
  return `${base}/functions/v1/eva-paglog-webhook?conta=${encodeURIComponent(ref)}`;
}

// ── Leitura ──────────────────────────────────────────────────────────────────────────────
const arr = (value: unknown) => (Array.isArray(value) ? value : []);

function parseAccount(value: unknown): GatewayAccount | null {
  const row = rec(value);
  const id = str(row.id);
  if (!id) return null;
  const status = str(row.status);
  const secret = row.secret ? rec(row.secret) : null;
  return {
    id,
    gateway: str(row.gateway) ?? "asaas",
    environment: str(row.environment) === "production" ? "production" : "sandbox",
    status: status === "active" || status === "suspended" || status === "closed" ? status : "draft",
    legalName: str(row.legalName) ?? "",
    legalDocument: str(row.legalDocument),
    accountRef: str(row.accountRef),
    updatedAt: str(row.updatedAt),
    webhookTokenConfigured: row.webhookTokenConfigured === true,
    secret:
      secret && str(secret.last4)
        ? { last4: str(secret.last4)!, setAt: str(secret.setAt), setBy: str(secret.setBy) }
        : null,
  };
}

export function parseGatewayContas(value: unknown): GatewayContas {
  const root = rec(value);
  return {
    generatedAt: str(root.generatedAt),
    providers: arr(root.providers)
      .map(rec)
      .filter((p) => str(p.code))
      .map((p) => ({
        code: str(p.code)!,
        name: str(p.name) ?? str(p.code)!,
        enabled: p.enabled === true,
      })),
    empresas: arr(root.empresas)
      .map(rec)
      .filter((e) => str(e.id))
      .map((e) => {
        const legal = e.legalIdentity ? rec(e.legalIdentity) : null;
        return {
          id: str(e.id)!,
          name: str(e.name) ?? "",
          slug: str(e.slug) ?? "",
          gatewayFlag: e.gatewayFlag === true,
          legalIdentity:
            legal && str(legal.cnpj)
              ? { cnpj: str(legal.cnpj)!, legalName: str(legal.legalName) ?? "" }
              : null,
          accounts: arr(e.accounts)
            .map(parseAccount)
            .filter((a): a is GatewayAccount => a !== null),
        };
      }),
  };
}

// ── Chamadas ─────────────────────────────────────────────────────────────────────────────
function fail(error: { message?: string } | null): never {
  const code = /(gateway_[a-z_]+|eva_billing_account_[a-z_]+)/.exec(error?.message ?? "")?.[0];
  throw new Error(gatewayMessage(code ?? null));
}

export async function fetchGatewayContas(empresaId: string) {
  const { data, error } = await evaRpc("eva_gateway_contas", { p_empresa_id: empresaId });
  if (error) fail(error);
  return parseGatewayContas(data);
}

export async function createGatewayAccount(input: {
  empresaId: string;
  gateway: string;
  environment: GatewayEnvironment;
  legalDocument: string;
  legalName: string;
  accountRef: string;
  webhookToken?: string;
  reason: string;
}) {
  const payload: Record<string, string> = {
    ownerKind: "customer",
    gateway: input.gateway,
    environment: input.environment,
    legalDocument: onlyDigits(input.legalDocument),
    legalName: input.legalName.trim(),
    accountRef: input.accountRef.trim(),
    apiKeyVaultName: vaultNameFor(input.gateway, input.environment, input.empresaId),
  };
  // O token do webhook vira hash no navegador; o valor em claro não sai daqui.
  if (input.webhookToken?.trim())
    payload.webhookTokenSha256 = await sha256Hex(input.webhookToken.trim());
  const { data, error } = await evaRpc("eva_billing_account_upsert", {
    p_empresa_id: input.empresaId,
    p_account_id: null,
    p_payload: payload,
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
  return rec(data);
}

export async function saveGatewayToken(input: {
  empresaId: string;
  billingAccountId: string;
  token: string;
  reason: string;
}) {
  const { data, error } = await evaRpc("eva_gateway_token_save", {
    p_empresa_id: input.empresaId,
    p_billing_account_id: input.billingAccountId,
    p_token: input.token.trim(),
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
  const row = rec(data);
  return { last4: str(row.last4), setAt: str(row.setAt) };
}
