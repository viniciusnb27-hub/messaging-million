import { useEffect, useState } from "react";
import { AlertCircle, CheckCircle2, ExternalLink, History, RefreshCw, Send } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { toast } from "sonner";
import type { Lead } from "../types";

type Action = "opportunity" | "close_sale" | "start_trial" | "convert_trial";
type Integration = {
  status: string;
  last_action: Action | null;
  last_error: string | null;
  erp_customer_id: string | null;
  erp_opportunity_id: string | null;
  erp_subscription_id: string | null;
  product_code: string | null;
  product_name: string | null;
  amount: number | null;
  quantity: number;
  contact_email: string | null;
  document: string | null;
  company_name: string | null;
  checkout_url: string | null;
  payment_id: string | null;
  payment_status: string | null;
  payment_confirmed_at: string | null;
};
type OutboxEntry = {
  id: string;
  action: Action;
  status: string;
  attempts: number;
  created_at: string;
  delivered_at: string | null;
  last_error: string | null;
};

const labels: Record<string, string> = {
  not_sent: "Não enviado",
  syncing: "Sincronizando",
  opportunity_created: "Oportunidade criada",
  sale_pending_approval: "Venda aguardando ERP",
  sold_pending_payment: "Aguardando pagamento",
  trial_active: "Trial ativo",
  conversion_pending: "Conversão pendente",
  won: "Ativo / ganho",
  lost: "Perdido",
  cancelled: "Cancelado",
  sync_error: "Erro de integração",
};

export function ErpIntegrationTab({ lead, onChanged }: { lead: Lead; onChanged: () => void }) {
  const [integration, setIntegration] = useState<Integration | null>(null);
  const [history, setHistory] = useState<OutboxEntry[]>([]);
  const [busy, setBusy] = useState<Action | null>(null);
  const [form, setForm] = useState({
    product_code: "",
    product_name: "",
    amount: lead.value ?? 0,
    quantity: 1,
    contact_email: "",
    document: "",
    company_name: "",
  });

  const load = async () => {
    const [integrationResult, historyResult] = await Promise.all([
      supabase.from("crm_erp_integrations").select("*").eq("lead_id", lead.id).maybeSingle(),
      supabase
        .from("erp_integration_outbox")
        .select("id,action,status,attempts,created_at,delivered_at,last_error")
        .eq("lead_id", lead.id)
        .order("created_at", { ascending: false })
        .limit(8),
    ]);
    const value = integrationResult.data as Integration | null;
    setIntegration(value);
    setHistory((historyResult.data ?? []) as OutboxEntry[]);
    if (value)
      setForm({
        product_code: value.product_code ?? "",
        product_name: value.product_name ?? "",
        amount: value.amount ?? lead.value ?? 0,
        quantity: value.quantity ?? 1,
        contact_email: value.contact_email ?? "",
        document: value.document ?? "",
        company_name: value.company_name ?? "",
      });
  };
  useEffect(() => {
    void load();
  }, [lead.id]);

  const run = async (action: Action, force_retry = false) => {
    if (!form.product_code.trim() || !form.product_name.trim())
      return toast.error("Informe produto e código.");
    setBusy(action);
    const { data, error } = await supabase.functions.invoke("erp-crm-command", {
      body: {
        empresa_id: lead.empresa_id,
        lead_id: lead.id,
        action,
        ...form,
        amount: Number(form.amount),
        quantity: Number(form.quantity),
        contact_email: form.contact_email || undefined,
        document: form.document || undefined,
        company_name: form.company_name || undefined,
        force_retry,
      },
    });
    setBusy(null);
    await load();
    onChanged();
    if (error || data?.error)
      return toast.error(data?.error?.message ?? error?.message ?? "Falha ao integrar.");
    toast.success(data?.idempotent ? "Operação já sincronizada." : "Enviado ao ERP.");
  };

  const status = integration?.status ?? lead.erp_sync_status ?? "not_sent";
  const checkoutUrl =
    integration?.checkout_url && /^https?:\/\//i.test(integration.checkout_url)
      ? integration.checkout_url
      : null;
  return (
    <section className="space-y-5">
      <div className="flex flex-wrap items-center gap-2">
        <Badge variant={status === "sync_error" ? "destructive" : "secondary"}>
          {labels[status] ?? status}
        </Badge>
        {integration?.erp_opportunity_id && (
          <span className="text-xs text-muted-foreground">
            Oportunidade: {integration.erp_opportunity_id}
          </span>
        )}
        {integration?.erp_subscription_id && (
          <span className="text-xs text-muted-foreground">
            Assinatura: {integration.erp_subscription_id}
          </span>
        )}
      </div>
      {(integration?.last_error || lead.erp_last_error) && (
        <Alert variant="destructive">
          <AlertCircle className="h-4 w-4" />
          <AlertTitle>Falha na sincronização</AlertTitle>
          <AlertDescription>{integration?.last_error || lead.erp_last_error}</AlertDescription>
        </Alert>
      )}
      {status !== "sync_error" && status !== "not_sent" && (
        <Alert>
          <CheckCircle2 className="h-4 w-4" />
          <AlertTitle>Integração rastreada</AlertTitle>
          <AlertDescription>
            Mover o card não cria cobrança. A venda só fica ativa após confirmação financeira.
          </AlertDescription>
        </Alert>
      )}
      {(checkoutUrl || integration?.payment_id || integration?.payment_status) && (
        <div className="rounded-lg border p-3 text-sm">
          <div className="flex flex-wrap items-center gap-2">
            <Badge variant="outline">
              Pagamento: {integration?.payment_status ?? "aguardando"}
            </Badge>
            {integration?.payment_id && (
              <span className="text-xs text-muted-foreground">ID: {integration.payment_id}</span>
            )}
            {integration?.payment_confirmed_at && (
              <span className="text-xs text-muted-foreground">
                Confirmado em {new Date(integration.payment_confirmed_at).toLocaleString("pt-BR")}
              </span>
            )}
            {checkoutUrl && (
              <Button size="sm" variant="outline" asChild>
                <a href={checkoutUrl} target="_blank" rel="noreferrer">
                  <ExternalLink className="mr-2 h-4 w-4" />
                  Abrir checkout
                </a>
              </Button>
            )}
          </div>
        </div>
      )}
      <div className="grid gap-4 sm:grid-cols-2">
        <div className="space-y-2">
          <Label>Código do produto</Label>
          <Input
            value={form.product_code}
            onChange={(e) => setForm({ ...form, product_code: e.target.value })}
          />
        </div>
        <div className="space-y-2">
          <Label>Produto</Label>
          <Input
            value={form.product_name}
            onChange={(e) => setForm({ ...form, product_name: e.target.value })}
          />
        </div>
        <div className="space-y-2">
          <Label>Valor</Label>
          <Input
            type="number"
            min="0"
            step="0.01"
            value={form.amount}
            onChange={(e) => setForm({ ...form, amount: Number(e.target.value) })}
          />
        </div>
        <div className="space-y-2">
          <Label>Quantidade de vidas</Label>
          <Input
            type="number"
            min="1"
            value={form.quantity}
            onChange={(e) => setForm({ ...form, quantity: Number(e.target.value) })}
          />
        </div>
        <div className="space-y-2">
          <Label>Documento</Label>
          <Input
            value={form.document}
            onChange={(e) => setForm({ ...form, document: e.target.value })}
          />
        </div>
        <div className="space-y-2">
          <Label>Empresa</Label>
          <Input
            value={form.company_name}
            onChange={(e) => setForm({ ...form, company_name: e.target.value })}
          />
        </div>
        <div className="space-y-2 sm:col-span-2">
          <Label>E-mail</Label>
          <Input
            type="email"
            value={form.contact_email}
            onChange={(e) => setForm({ ...form, contact_email: e.target.value })}
          />
        </div>
      </div>
      <div className="grid gap-2 sm:grid-cols-2">
        <Button variant="outline" disabled={!!busy} onClick={() => run("opportunity")}>
          <Send className="mr-2 h-4 w-4" />
          Enviar oportunidade
        </Button>
        <Button
          disabled={!!busy || status === "sold_pending_payment" || status === "won"}
          onClick={() => run("close_sale")}
        >
          <Send className="mr-2 h-4 w-4" />
          Gerar cobrança
        </Button>
        <Button variant="outline" disabled={!!busy} onClick={() => run("start_trial")}>
          Iniciar trial
        </Button>
        <Button variant="outline" disabled={!!busy} onClick={() => run("convert_trial")}>
          Converter trial
        </Button>
      </div>
      {status === "sync_error" && (
        <Button
          variant="destructive"
          disabled={!!busy || !integration?.last_action}
          onClick={() => integration?.last_action && run(integration.last_action, true)}
        >
          <RefreshCw className="mr-2 h-4 w-4" />
          Reprocessar
        </Button>
      )}
      {history.length > 0 && (
        <div className="rounded-lg border p-3">
          <div className="mb-2 flex items-center gap-2 text-sm font-medium">
            <History className="h-4 w-4" />
            Histórico de tentativas
          </div>
          <div className="space-y-2">
            {history.map((item) => (
              <div key={item.id} className="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs">
                <Badge
                  variant={
                    item.status === "failed" || item.status === "dead_letter"
                      ? "destructive"
                      : "outline"
                  }
                >
                  {item.status}
                </Badge>
                <span>{item.action}</span>
                <span>Tentativa {item.attempts}</span>
                <span className="text-muted-foreground">
                  {new Date(item.created_at).toLocaleString("pt-BR")}
                </span>
                {item.last_error && <span className="text-destructive">{item.last_error}</span>}
              </div>
            ))}
          </div>
        </div>
      )}
    </section>
  );
}
