/**
 * Portal da família (frente L32, Cruzeiro do Sul).
 *
 * O titular entra pelo mesmo caminho da segunda via (CPF + código) e recebe o
 * token da sessão curta. Aqui só chegam ações com esse token: a Edge Function
 * calcula o hash e o banco confere a sessão, a empresa e a família
 * (gestor.family_portal_*, migration 202610190060). Nenhuma tabela é lida
 * direto daqui.
 */

export type FamilyPortalAction = "portal" | "portal-document" | "portal-telemedicine";

export const FAMILY_PORTAL_ACTIONS: readonly FamilyPortalAction[] = [
  "portal",
  "portal-document",
  "portal-telemedicine",
];

/** Validade do link assinado do PDF do contrato (segundos). */
export const CONTRACT_LINK_SECONDS = 120;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type RpcResult = { data: unknown; error: { message?: string } | null };
type SignedUrlResult = { data: { signedUrl: string } | null; error: unknown };

/** O mínimo do cliente Supabase (service_role) que o portal usa. */
export interface FamilyPortalClient {
  rpc(fn: string, args: Record<string, unknown>): PromiseLike<RpcResult>;
  storage: {
    from(bucket: string): {
      createSignedUrl(
        path: string,
        expiresIn: number,
        options?: { download?: string | boolean },
      ): PromiseLike<SignedUrlResult>;
    };
  };
}

export interface FamilyPortalContext {
  client: FamilyPortalClient;
  tokenHash: string;
  ipHash?: string;
  userAgentHash?: string;
  decrypt: (ciphertext: string) => Promise<Record<string, unknown>>;
}

export function isFamilyPortalAction(action: string): action is FamilyPortalAction {
  return (FAMILY_PORTAL_ACTIONS as readonly string[]).includes(action);
}

async function callRpc(
  client: FamilyPortalClient,
  fn: string,
  args: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const { data, error } = await client.rpc(fn, args);
  if (error) throw new Error(error.message || "Não foi possível abrir o portal.");
  if (!data || typeof data !== "object") throw new Error("Portal indisponível no momento.");
  return data as Record<string, unknown>;
}

/** Só https; http apenas em endereço local de desenvolvimento. */
export function safeAccessUrl(value: unknown): string | null {
  if (typeof value !== "string" || !value) return null;
  try {
    const url = new URL(value);
    if (url.protocol === "https:") return url.toString();
    if (url.protocol === "http:" && ["localhost", "127.0.0.1"].includes(url.hostname)) {
      return url.toString();
    }
    return null;
  } catch {
    return null;
  }
}

function requiredUuid(value: unknown, message: string): string {
  const text = String(value ?? "");
  if (!UUID.test(text)) throw new Error(message);
  return text;
}

export async function handleFamilyPortalAction(
  action: FamilyPortalAction,
  body: Record<string, unknown>,
  context: FamilyPortalContext,
): Promise<Record<string, unknown>> {
  const common = {
    p_token_hash: context.tokenHash,
    p_request_ip_hash: context.ipHash ?? null,
    p_user_agent_hash: context.userAgentHash ?? null,
  };

  if (action === "portal") {
    return callRpc(context.client, "family_portal_overview", common);
  }

  if (action === "portal-document") {
    const contractId = requiredUuid(body.contractId, "Documento não encontrado.");
    const document = await callRpc(context.client, "family_portal_contract_document", {
      ...common,
      p_contract_id: contractId,
    });
    const bucket = String(document.bucket ?? "");
    const objectPath = String(document.objectPath ?? "");
    if (bucket !== "gestor-contract-documents" || !objectPath) {
      throw new Error("Documento não encontrado.");
    }
    const fileName = String(document.fileName ?? "contrato.pdf");
    const { data, error } = await context.client.storage
      .from(bucket)
      .createSignedUrl(objectPath, CONTRACT_LINK_SECONDS, { download: fileName });
    if (error || !data?.signedUrl) throw new Error("Documento indisponível no momento.");
    return { url: data.signedUrl, fileName, expiresInSeconds: CONTRACT_LINK_SECONDS };
  }

  const memberId = requiredUuid(body.memberId, "Beneficiário não encontrado.");
  const access = await callRpc(context.client, "family_portal_telemedicine_access", {
    ...common,
    p_member_id: memberId,
  });
  const ciphertext = String(access.accessCiphertext ?? "");
  let url: string | null = null;
  try {
    const decoded = await context.decrypt(ciphertext);
    url = safeAccessUrl(decoded.url ?? decoded.value);
  } catch {
    url = null;
  }
  if (!url) throw new Error("Acesso à telemedicina indisponível no momento.");
  return { url };
}
