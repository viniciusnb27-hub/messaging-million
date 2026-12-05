import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

// Estas RPCs ainda não estão em produção, então não entram no catálogo gerado (rpc-types.ts).
// Quando entrarem, tirar este cast.
const rpc = createRpcCaller("eva_api_manager_rpc_failed") as unknown as <T>(
  name: string,
  args: Record<string, unknown>,
) => Promise<T>;

export const FLAG_API_MANAGER = "eva.api_manager";

export type ApiEnvironment = "sandbox" | "production";
export type ApiClientStatus = "pending" | "authorized" | "revoked";

export type ApiScope = { scope: string; product: string; label: string };

export type ApiClient = {
  id: string;
  partner_name: string;
  description: string | null;
  environment: ApiEnvironment;
  client_id: string;
  secret_last4: string;
  scopes: string[];
  status: ApiClientStatus;
  expired: boolean;
  expires_at: string | null;
  created_at: string;
  authorized_at: string | null;
  revoked_at: string | null;
  revoke_reason: string | null;
  secret_rotated_at: string | null;
};

/** Só a criação e a troca de segredo devolvem `client_secret`, e uma única vez. */
export type ApiClientWithSecret = ApiClient & { client_secret: string };

/** Parceiro é escolhido numa lista; criar um novo é um passo à parte (decisão do dono, 07/11). */
export type ApiPartner = { id: string; name: string; created_at: string; client_count: number };

export type ApiClientDraft = {
  partnerId: string;
  description: string;
  environment: ApiEnvironment;
  scopes: string[];
  expiresAt: string | null;
};

// Códigos mais específicos primeiro: a busca para no primeiro que aparece no erro.
const ERROR_MESSAGES: Record<string, string> = {
  "API-MANAGER-404-PARTNER": "Parceiro não encontrado nesta empresa. Escolha outro da lista.",
  "API-MANAGER-409-PARTNER": "Já existe um parceiro com esse nome. Escolha-o na lista.",
  "API-MANAGER-422-PARTNER-NAME": "O nome do parceiro precisa ter entre 2 e 160 caracteres.",
  "API-MANAGER-403": "Só a Diretoria pode gerenciar credenciais de API.",
  "API-MANAGER-404": "Credencial não encontrada nesta empresa.",
  "API-MANAGER-409-STATUS": "A situação da credencial não permite esta ação.",
  "API-MANAGER-409-EXPIRED": "A credencial venceu. Gere uma nova.",
  "API-MANAGER-422-ENVIRONMENT": "Escolha o ambiente da credencial.",
  "API-MANAGER-422-SCOPES": "Escolha ao menos uma permissão válida.",
  "API-MANAGER-422-EXPIRES": "A validade precisa ser uma data futura.",
  "API-MANAGER-422-REASON": "Informe o motivo da revogação.",
};

export function apiManagerErrorMessage(error: unknown): string {
  const text = error instanceof Error ? error.message : "";
  const code = Object.keys(ERROR_MESSAGES).find((key) => text.includes(key));
  return code ? ERROR_MESSAGES[code] : "Não foi possível concluir. Tente novamente.";
}

/** Vencida conta como situação própria: a credencial pode seguir autorizada no banco. */
export function apiClientStatusLabel(client: Pick<ApiClient, "status" | "expired">): string {
  if (client.status === "revoked") return "Revogada";
  if (client.expired) return "Vencida";
  return client.status === "authorized" ? "Autorizada" : "Aguardando autorização";
}

export function canAuthorizeApiClient(client: Pick<ApiClient, "status" | "expired">): boolean {
  return client.status === "pending" && !client.expired;
}

export function validateApiClientDraft(draft: ApiClientDraft): string | null {
  if (!draft.partnerId) return "Escolha o parceiro.";
  if (draft.scopes.length === 0) return "Escolha ao menos uma permissão.";
  return null;
}

export function useApiManager(empresaId: string | undefined) {
  const queryClient = useQueryClient();
  const clientsKey = ["eva-api-clients", empresaId];
  const refresh = () => queryClient.invalidateQueries({ queryKey: clientsKey });

  const clients = useQuery({
    queryKey: clientsKey,
    enabled: Boolean(empresaId),
    queryFn: () => rpc<ApiClient[]>("eva_api_client_list", { p_empresa_id: empresaId }),
  });
  const scopes = useQuery({
    queryKey: ["eva-api-scopes", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 5 * 60_000,
    queryFn: () => rpc<ApiScope[]>("eva_api_manager_scope_list", { p_empresa_id: empresaId }),
  });
  const partnersKey = ["eva-api-partners", empresaId];
  const partners = useQuery({
    queryKey: partnersKey,
    enabled: Boolean(empresaId),
    queryFn: () => rpc<ApiPartner[]>("eva_api_partner_list", { p_empresa_id: empresaId }),
  });
  const createPartner = useMutation({
    mutationFn: (name: string) =>
      rpc<ApiPartner>("eva_api_partner_create", { p_empresa_id: empresaId, p_name: name.trim() }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: partnersKey }),
  });
  const create = useMutation({
    mutationFn: (draft: ApiClientDraft) =>
      rpc<ApiClientWithSecret>("eva_api_client_create", {
        p_empresa_id: empresaId,
        p_partner_id: draft.partnerId,
        p_description: draft.description.trim(),
        p_environment: draft.environment,
        p_scopes: draft.scopes,
        p_expires_at: draft.expiresAt,
      }),
    onSuccess: refresh,
  });
  const authorize = useMutation({
    mutationFn: (clientId: string) =>
      rpc<ApiClient>("eva_api_client_authorize", {
        p_empresa_id: empresaId,
        p_client_id: clientId,
      }),
    onSuccess: refresh,
  });
  const revoke = useMutation({
    mutationFn: ({ clientId, reason }: { clientId: string; reason: string }) =>
      rpc<ApiClient>("eva_api_client_revoke", {
        p_empresa_id: empresaId,
        p_client_id: clientId,
        p_reason: reason,
      }),
    onSuccess: refresh,
  });
  const rotate = useMutation({
    mutationFn: (clientId: string) =>
      rpc<ApiClientWithSecret>("eva_api_client_rotate_secret", {
        p_empresa_id: empresaId,
        p_client_id: clientId,
      }),
    onSuccess: refresh,
  });

  return { clients, scopes, partners, createPartner, create, authorize, revoke, rotate };
}
