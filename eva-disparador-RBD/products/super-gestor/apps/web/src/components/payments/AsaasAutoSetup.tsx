import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { PlugZap, Webhook } from "lucide-react";
import { toast } from "sonner";
import { Badge, Button, Field, Skeleton } from "../ui";
import {
  fetchAsaasOrgSetup,
  runAsaasOrgSetup,
  type AsaasConnectionStatus,
  type AsaasOrgSetupAction,
} from "../../lib/asaas-org-setup";
import type { PaymentSettings } from "../../lib/payment-settings";

const connectionBadge: Record<
  AsaasConnectionStatus,
  { tone: "neutral" | "success" | "danger"; label: string }
> = {
  UNTESTED: { tone: "neutral", label: "Conexão não testada" },
  OK: { tone: "success", label: "Conexão confirmada" },
  FAILED: { tone: "danger", label: "Conexão recusada" },
};

/**
 * Teste da conexão (Sandbox) e registro automático do webhook na conta Asaas
 * do parceiro. Só o proprietário da empresa ou a equipe Yatta consegue usar;
 * a chave e o token ficam no servidor.
 */
export function AsaasAutoSetup({ settings }: { settings: PaymentSettings }) {
  const queryClient = useQueryClient();
  const [email, setEmail] = useState("");
  const queryKey = ["asaas-org-setup", settings.organizationId] as const;
  const status = useQuery({
    queryKey,
    queryFn: () => fetchAsaasOrgSetup(settings.organizationId),
  });
  const action = useMutation({
    mutationFn: (kind: AsaasOrgSetupAction) =>
      runAsaasOrgSetup({
        organizationId: settings.organizationId,
        action: kind,
        ...(kind === "register_webhook" ? { notificationEmail: email } : {}),
      }),
    onSuccess: (message) => {
      toast.success(message);
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: (error) => {
      toast.error(error instanceof Error ? error.message : "Não foi possível falar com o Asaas.");
      void queryClient.invalidateQueries({ queryKey });
    },
  });

  if (settings.asaasEnvironment !== "SANDBOX") {
    return (
      <p className="payments-note" role="status">
        A configuração automática vale só para o Sandbox por enquanto. Em Produção, siga os passos
        acima.
      </p>
    );
  }

  return (
    <section className="payments-stack" aria-labelledby="asaas-auto-setup-title">
      <h3 className="payments-section-title" id="asaas-auto-setup-title">
        Configuração automática · Sandbox
      </h3>
      {status.isLoading ? (
        <Skeleton className="detail-skeleton" />
      ) : status.error ? (
        <p className="payments-note payments-note-danger" role="alert">
          {status.error.message}
        </p>
      ) : status.data ? (
        <>
          <div className="payments-inline">
            <Badge tone={connectionBadge[status.data.connectionStatus].tone}>
              {connectionBadge[status.data.connectionStatus].label}
            </Badge>
            {status.data.webhookRegistered ? (
              <Badge tone="success">Webhook registrado</Badge>
            ) : (
              <Badge tone="warning">Webhook não registrado</Badge>
            )}
          </div>
          <div className="payments-inline">
            <Button
              variant="secondary"
              disabled={action.isPending || !status.data.asaasKeyConfigured}
              onClick={() => action.mutate("test")}
            >
              <PlugZap size={16} /> Testar conexão
            </Button>
          </div>
          {!status.data.asaasKeyConfigured && (
            <p className="payments-note">Salve a chave de API do Asaas para testar a conexão.</p>
          )}
          <Field
            label="E-mail para avisos do webhook"
            hint="O Asaas avisa este e-mail se o webhook parar de entregar eventos."
          >
            <input
              type="email"
              name="asaas-webhook-email"
              autoComplete="email"
              value={email}
              onChange={(event) => setEmail(event.target.value)}
            />
          </Field>
          <div className="payments-inline">
            <Button
              disabled={action.isPending || status.data.connectionStatus !== "OK" || !email.trim()}
              onClick={() => action.mutate("register_webhook")}
            >
              <Webhook size={16} />
              {status.data.webhookRegistered ? "Registrar de novo" : "Registrar webhook"}
            </Button>
          </div>
        </>
      ) : null}
    </section>
  );
}
