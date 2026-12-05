import { useState, type FormEvent } from "react";
import { Copy, KeyRound, RefreshCw } from "lucide-react";
import { toast } from "sonner";
import { Badge, Button, Field } from "../ui";
import {
  asaasEnvironmentLabels,
  asaasKeyEnvironmentHint,
  asaasWebhookUrl,
  generateWebhookToken,
  validateAsaasApiKey,
  type PaymentSettings,
} from "../../lib/payment-settings";
import { copyToClipboard } from "./copy-to-clipboard";
import { useStoreAsaasCredentials } from "./use-payment-settings";

const asaasPanelHost = {
  SANDBOX: "sandbox.asaas.com",
  PRODUCTION: "www.asaas.com",
} as const;

export function AsaasSetup({
  settings,
  webhookUrl = asaasWebhookUrl(),
}: {
  settings: PaymentSettings;
  webhookUrl?: string;
}) {
  // A chave e o token só existem neste estado até o envio. Depois de salvos
  // eles são apagados da tela e nunca voltam do servidor.
  const [apiKey, setApiKey] = useState("");
  const [webhookToken, setWebhookToken] = useState("");
  const [error, setError] = useState<string>();
  const credentials = useStoreAsaasCredentials();

  const environment = settings.asaasEnvironment;
  const keyEnvironment = asaasKeyEnvironmentHint(apiKey);
  const environmentMismatch = Boolean(keyEnvironment && keyEnvironment !== environment);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const validation = validateAsaasApiKey(apiKey);
    if (validation) {
      setError(validation);
      return;
    }
    setError(undefined);
    try {
      await credentials.save({
        organizationId: settings.organizationId,
        apiKey,
        ...(webhookToken ? { webhookToken } : {}),
      });
      setApiKey("");
      setWebhookToken("");
      toast.success(
        webhookToken ? "Chave e token do webhook salvos." : "Chave do Asaas salva com segurança.",
      );
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Não foi possível salvar a chave.");
    }
  }

  return (
    <section className="payments-stack" aria-labelledby="asaas-setup-title">
      <h3 className="payments-section-title" id="asaas-setup-title">
        Configurar o Asaas · {asaasEnvironmentLabels[environment]}
      </h3>

      <form onSubmit={(event) => void handleSubmit(event)} autoComplete="off" noValidate>
        <ol className="payments-steps">
          <li>
            <h4>Copie a chave de API no Asaas</h4>
            <p>
              Entre em <strong>{asaasPanelHost[environment]}</strong>, abra o menu Integrações e
              gere uma chave de API. Use a chave do mesmo ambiente escolhido acima.
            </p>
            <div className="payments-inline">
              {settings.asaasKeyConfigured ? (
                <Badge tone="success">Chave configurada</Badge>
              ) : (
                <Badge tone="warning">Nenhuma chave cadastrada</Badge>
              )}
            </div>
            <Field
              label={settings.asaasKeyConfigured ? "Substituir chave de API" : "Chave de API"}
              hint="A chave é gravada no cofre do servidor e não é exibida de novo."
            >
              <input
                type="password"
                name="asaas-api-key"
                autoComplete="new-password"
                spellCheck={false}
                autoCapitalize="off"
                value={apiKey}
                placeholder={
                  settings.asaasKeyConfigured
                    ? "Chave configurada. Cole uma nova para substituir."
                    : "Cole a chave de API do Asaas"
                }
                onChange={(event) => setApiKey(event.target.value)}
              />
            </Field>
            {environmentMismatch && keyEnvironment && (
              <p className="payments-note payments-note-warning" role="status">
                Esta chave parece ser de {asaasEnvironmentLabels[keyEnvironment]}, mas o ambiente
                salvo é {asaasEnvironmentLabels[environment]}. Confira antes de salvar.
              </p>
            )}
          </li>

          <li>
            <h4>Gere o token do webhook</h4>
            <p>
              O token protege a URL do webhook. Ele aparece só agora: copie antes de salvar.
              {settings.asaasKeyConfigured &&
                " Para trocar o token depois, cole a chave de API de novo."}
            </p>
            {webhookToken ? (
              <div className="payments-copy-row">
                <input
                  aria-label="Token do webhook"
                  readOnly
                  value={webhookToken}
                  onFocus={(event) => event.currentTarget.select()}
                />
                <Button
                  variant="secondary"
                  onClick={() => void copyToClipboard(webhookToken, "Token copiado.")}
                >
                  <Copy size={16} /> Copiar token
                </Button>
                <Button variant="ghost" onClick={() => setWebhookToken(generateWebhookToken())}>
                  <RefreshCw size={16} /> Gerar outro
                </Button>
              </div>
            ) : (
              <div className="payments-inline">
                <Button variant="secondary" onClick={() => setWebhookToken(generateWebhookToken())}>
                  <KeyRound size={16} /> Gerar token do webhook
                </Button>
              </div>
            )}
          </li>

          <li>
            <h4>Salve no EVA Flow</h4>
            {error && (
              <p className="payments-note payments-note-danger" role="alert">
                {error}
              </p>
            )}
            <div className="payments-inline">
              <Button type="submit" disabled={credentials.isPending || !apiKey.trim()}>
                {credentials.isPending
                  ? "Salvando..."
                  : webhookToken
                    ? "Salvar chave e token"
                    : "Salvar chave"}
              </Button>
            </div>
          </li>

          <li>
            <h4>Cadastre o webhook no Asaas</h4>
            <p>No Asaas, abra Integrações, depois Webhooks, e crie um webhook com:</p>
            <div className="payments-copy-row">
              <input
                aria-label="URL do webhook"
                readOnly
                value={webhookUrl}
                onFocus={(event) => event.currentTarget.select()}
              />
              <Button
                variant="secondary"
                onClick={() => void copyToClipboard(webhookUrl, "URL do webhook copiada.")}
              >
                <Copy size={16} /> Copiar URL
              </Button>
            </div>
            <ul>
              <li>URL do webhook: o endereço acima.</li>
              <li>Token de autenticação: o token gerado no passo 2.</li>
              <li>Versão da API: v3. Fila de sincronização: ativada.</li>
              <li>Eventos: todos os eventos de cobrança.</li>
              <li>E-mail: o do responsável financeiro, para avisos de falha.</li>
            </ul>
          </li>

          <li>
            <h4>Confira o status</h4>
            <p>
              Depois de cadastrar, o status acima deve mostrar <strong>Webhook configurado</strong>.
              Se continuar pendente, confira a URL e o token. Em Sandbox, crie uma cobrança de teste
              para ver o evento chegar.
            </p>
          </li>
        </ol>
      </form>
    </section>
  );
}
