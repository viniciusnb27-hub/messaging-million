import { decryptJson } from "./crypto.ts";
import { persistInbox } from "./inbox.ts";
import type { EnvReader, ProviderWebhookDependencies } from "./provider-webhook.ts";
import { serviceClient } from "./supabase.ts";

/**
 * Dependências reais dos webhooks MobiMedical/assinatura.
 *
 * Segredo por empresa: integration_connections.encrypted_credentials da
 * empresa e do provedor, cifrado com GESTOR_DATA_ENCRYPTION_KEY (encryptJson), com o
 * campo webhookSecret. Se a linha tiver credenciais que não podem ser lidas, o
 * erro sobe e o webhook recusa.
 */
export function supabaseProviderWebhookDependencies(env: EnvReader): ProviderWebhookDependencies {
  let client: ReturnType<typeof serviceClient> | null = null;
  const currentClient = () => (client ??= serviceClient());

  return {
    env,
    async organizationSecret(organizationId, provider) {
      const { data, error } = await currentClient()
        .from("integration_connections")
        .select("encrypted_credentials")
        .eq("organization_id", organizationId)
        .eq("provider", provider)
        .maybeSingle();
      if (error) throw new Error("integration_connection_unavailable");
      const ciphertext = data?.encrypted_credentials as string | null | undefined;
      if (!ciphertext) return null;
      const key = env.get("GESTOR_DATA_ENCRYPTION_KEY");
      if (!key) throw new Error("integration_credentials_unreadable");
      const credentials = await decryptJson(ciphertext, key);
      const secret = credentials.webhookSecret;
      return typeof secret === "string" && secret.length > 0 ? secret : null;
    },
    persist(input) {
      return persistInbox(currentClient(), input);
    },
  };
}
