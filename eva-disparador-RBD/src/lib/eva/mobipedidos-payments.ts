import { useQuery } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Gateway do Pix do consumidor por loja: a Diretoria escolhe Asaas ou Paglog e cadastra a conta do
 * CNPJ da loja. A chave e o token vão direto para o Vault; a tela só recebe data e 4 últimos.
 * Regras no banco (20261110100030_eva_pedidos_pix_diretoria.sql).
 */
const rpc = createRpcCaller("eva_mobipedidos_payments_rpc_failed");

export type PixGateway = "asaas" | "paglog";
export type PixEnvironment = "sandbox" | "production";
export type PixAccountStatus = "draft" | "active" | "suspended" | "closed";

export type PixStoreAccount = {
  id: string;
  gateway: PixGateway;
  environment: PixEnvironment;
  status: PixAccountStatus;
  accountRef: string;
  legalDocument: string;
  legalName: string;
  apiKeyLast4: string | null;
  apiKeySetAt: string | null;
  webhookTokenSetAt: string | null;
  webhookPath: string;
};

export type PixStoreConfig = {
  flagEnabled: boolean;
  ready: boolean;
  settings: {
    gateway: PixGateway | null;
    environment: PixEnvironment;
    pixEnabled: boolean;
    pixTtlMinutes: number;
    updatedAt: string | null;
  };
  providers: { code: string; name: string; enabled: boolean }[];
  accounts: PixStoreAccount[];
};

export const PIX_ACCOUNT_STATUS_LABEL: Record<PixAccountStatus, string> = {
  draft: "Rascunho",
  active: "Ativa",
  suspended: "Suspensa",
  closed: "Encerrada",
};

const MESSAGES: Record<string, string> = {
  eva_billing_account_owner_required: "Só a Diretoria configura o gateway da loja.",
  mp_payment_reason_required: "Escreva o motivo, com pelo menos 5 letras.",
  mp_payment_invalid_payload: "Confira os campos. Para ligar o Pix, escolha um gateway.",
  mp_payment_secret_invalid: "A chave precisa ter pelo menos 16 caracteres, sem espaços.",
  mp_payment_secret_forbidden: "A chave não pode ir junto do cadastro da conta.",
  mp_payment_account_incomplete: "Salve a chave e o token do webhook antes de ativar.",
  mp_payment_account_closed: "Esta conta está encerrada.",
  mp_payment_account_not_found: "Conta não encontrada nesta loja.",
  mp_payment_account_not_editable: "Só conta em rascunho pode ser editada.",
};

export function pixMessage(error: unknown): string {
  const text = error instanceof Error ? error.message : "";
  const key = Object.keys(MESSAGES).find((code) => text.includes(code));
  return key ? MESSAGES[key]! : "Não foi possível salvar. Tente de novo.";
}

export const isPixOwnerRefusal = (error: unknown) =>
  error instanceof Error && error.message.includes("eva_billing_account_owner_required");

export const pixConfigKey = (restaurantId: string) =>
  ["mobipedidos-backoffice", "pix-config", restaurantId] as const;

export function usePixStoreConfig(restaurantId: string) {
  return useQuery({
    queryKey: pixConfigKey(restaurantId),
    queryFn: () =>
      rpc<PixStoreConfig>("eva_mobipedidos_payment_config", { p_restaurant_id: restaurantId }),
    retry: false,
  });
}

export const savePixSettings = (
  restaurantId: string,
  payload: {
    gateway: PixGateway | null;
    environment: PixEnvironment;
    pixEnabled: boolean;
    pixTtlMinutes: number;
  },
  reason: string,
) =>
  rpc<PixStoreConfig>("eva_mobipedidos_payment_config_save", {
    p_restaurant_id: restaurantId,
    p_payload: payload,
    p_reason: reason,
  });

export const savePixAccount = (
  restaurantId: string,
  payload: {
    gateway: PixGateway;
    environment: PixEnvironment;
    accountRef: string;
    legalDocument: string;
    legalName: string;
  },
  reason: string,
) =>
  rpc<PixStoreConfig>("eva_mobipedidos_payment_account_save", {
    p_restaurant_id: restaurantId,
    p_account_id: null,
    p_payload: payload,
    p_reason: reason,
  });

export const savePixSecret = (
  restaurantId: string,
  accountId: string,
  kind: "api_key" | "webhook_token",
  secret: string,
  reason: string,
) =>
  rpc<{ last4: string | null }>("eva_mobipedidos_payment_secret_save", {
    p_restaurant_id: restaurantId,
    p_account_id: accountId,
    p_kind: kind,
    p_secret: secret,
    p_reason: reason,
  });

export const setPixAccountStatus = (
  restaurantId: string,
  accountId: string,
  status: Exclude<PixAccountStatus, "draft">,
  reason: string,
) =>
  rpc<PixStoreConfig>("eva_mobipedidos_payment_account_status", {
    p_restaurant_id: restaurantId,
    p_account_id: accountId,
    p_status: status,
    p_reason: reason,
  });
