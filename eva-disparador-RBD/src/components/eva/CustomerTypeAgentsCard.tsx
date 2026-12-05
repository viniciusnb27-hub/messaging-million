import { useCallback, useEffect, useState } from "react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  CUSTOMER_TYPES,
  CUSTOMER_TYPE_LABELS,
  configureCustomerTypeAgents,
  customerTypeAgentsPatch,
  fetchChipRouterOverview,
  fetchCustomerTypeAgents,
  type ChipRouterAgent,
  type CustomerType,
  type CustomerTypeAgentsOverview,
} from "@/lib/eva/chip-pool-client";
import { describeError } from "@/lib/eva/conversation-errors";

const NO_AGENT = "__none__";

/** A EVA escolhe o agente pelo tipo de cliente (plano de chips do C-Level). */
export function CustomerTypeAgentsCard({ empresaId }: { empresaId: string }) {
  const [overview, setOverview] = useState<CustomerTypeAgentsOverview | null>(null);
  const [agents, setAgents] = useState<ChipRouterAgent[]>([]);
  const [form, setForm] = useState<Partial<Record<CustomerType, string>>>({});
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const load = useCallback(async () => {
    try {
      const [typeAgents, router] = await Promise.all([
        fetchCustomerTypeAgents(empresaId),
        fetchChipRouterOverview(empresaId),
      ]);
      setOverview(typeAgents);
      setForm(typeAgents.agents ?? {});
      setAgents(router.agents ?? []);
      setError(null);
    } catch (loadError) {
      setError(describeError(loadError, "Não foi possível ler o agente por tipo de cliente."));
    }
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  if (error) {
    return (
      <Card>
        <CardHeader>
          <CardTitle>Agente por tipo de cliente</CardTitle>
        </CardHeader>
        <CardContent>
          <p className="text-sm text-muted-foreground">{error}</p>
        </CardContent>
      </Card>
    );
  }
  if (!overview) return null;
  const canManage = overview.ownerCanManage;

  const save = async () => {
    const patch = customerTypeAgentsPatch(overview.agents ?? {}, form);
    if (Object.keys(patch).length === 0) return toast.info("Nada mudou.");
    if (!reason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setSaving(true);
    try {
      const next = await configureCustomerTypeAgents(empresaId, patch, reason.trim());
      setOverview(next);
      setForm(next.agents);
      setReason("");
      toast.success("Agentes por tipo de cliente atualizados.");
    } catch (saveError) {
      toast.error(describeError(saveError, "Não foi possível salvar."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center justify-between gap-4">
          <span>Agente por tipo de cliente</span>
          <Badge
            className={
              overview.enabled ? "bg-success/15 text-success" : "bg-muted text-muted-foreground"
            }
          >
            {overview.enabled ? "Ligado" : "Desligado (flag eva.chips_agente_por_tipo)"}
          </Badge>
        </CardTitle>
      </CardHeader>
      <CardContent className="space-y-4">
        <p className="text-sm text-muted-foreground">
          Na chegada de cada mensagem a EVA acha a ficha do cliente (telefone, CPF ou CNPJ), vê
          contratos e portal e escolhe o agente do tipo. Sem agente para o tipo, usa o agente do
          roteador; sem nenhum, a mensagem vai para o Inbox &quot;Sem atendente&quot;. Com a flag
          ligada o agente fixo do chip deixa de valer: configure pelo menos o cliente novo.
        </p>
        <div className="grid gap-4 md:grid-cols-2">
          {CUSTOMER_TYPES.map((type) => (
            <div key={type} className="space-y-2">
              <Label htmlFor={`customer-type-${type}`}>
                {CUSTOMER_TYPE_LABELS[type]}
                {overview.counts?.[type] ? (
                  <span className="ml-2 text-xs text-muted-foreground">
                    {overview.counts?.[type]} fichas
                  </span>
                ) : null}
              </Label>
              <Select
                value={form[type] ?? NO_AGENT}
                disabled={!canManage}
                onValueChange={(value) =>
                  setForm((current) => {
                    const next = { ...current };
                    if (value === NO_AGENT) delete next[type];
                    else next[type] = value;
                    return next;
                  })
                }
              >
                <SelectTrigger id={`customer-type-${type}`}>
                  <SelectValue placeholder="Sem agente" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value={NO_AGENT}>Sem agente (usa o do roteador)</SelectItem>
                  {agents.map((agent) => (
                    <SelectItem key={agent.id} value={agent.id}>
                      {agent.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          ))}
        </div>
        {canManage ? (
          <div className="flex flex-wrap items-end gap-3">
            <div className="min-w-64 flex-1 space-y-2">
              <Label htmlFor="customer-type-reason">Motivo</Label>
              <Input
                id="customer-type-reason"
                value={reason}
                onChange={(event) => setReason(event.target.value)}
                placeholder="Ex.: cliente ativo vai para o suporte"
              />
            </div>
            <Button onClick={() => void save()} disabled={saving}>
              Salvar agentes
            </Button>
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">Só o dono (Diretoria no EVA Flow) altera.</p>
        )}
      </CardContent>
    </Card>
  );
}
