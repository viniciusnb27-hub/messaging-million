import { useCallback, useEffect, useState } from "react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  configureChipRouter,
  fetchChipRouterOverview,
  type ChipRouterOverview,
} from "@/lib/eva/chip-pool-client";
import { describeError } from "@/lib/eva/conversation-errors";

const NO_AGENT = "__none__";

/** Roteador de chips da EVA no plano de chips do C-Level. */
export function ChipRouterCard({ empresaId }: { empresaId: string }) {
  const [overview, setOverview] = useState<ChipRouterOverview | null>(null);
  const [agentId, setAgentId] = useState<string>(NO_AGENT);
  const [message, setMessage] = useState("");
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const apply = (data: ChipRouterOverview) => {
    setOverview(data);
    setAgentId(data.defaultAgentId ?? NO_AGENT);
    setMessage(data.continuityMessage);
  };

  const load = useCallback(async () => {
    try {
      apply(await fetchChipRouterOverview(empresaId));
      setError(null);
    } catch (loadError) {
      setError(describeError(loadError, "Não foi possível ler o roteador."));
    }
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  if (error) {
    return (
      <Card>
        <CardHeader>
          <CardTitle>Roteador de chips da EVA</CardTitle>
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
    if (!message.trim()) return toast.error("Escreva a mensagem de continuidade.");
    if (!reason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setSaving(true);
    try {
      apply(
        await configureChipRouter({
          empresaId,
          defaultAgentId: agentId === NO_AGENT ? null : agentId,
          continuityMessage: message.trim(),
          reason: reason.trim(),
        }),
      );
      setReason("");
      toast.success("Roteador atualizado.");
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
          <span>Roteador de chips da EVA</span>
          <Badge
            className={
              overview.enabled ? "bg-success/15 text-success" : "bg-muted text-muted-foreground"
            }
          >
            {overview.enabled ? "Ligado" : "Desligado (flag eva.chips_roteador)"}
          </Badge>
        </CardTitle>
      </CardHeader>
      <CardContent className="space-y-4">
        <p className="text-sm text-muted-foreground">
          Com o roteador ligado, qualquer chip da empresa recebe e responde. Se o chip da conversa
          cair, a resposta sai pelo próximo chip saudável e o cliente recebe antes a mensagem de
          continuidade. O escopo de resposta do agente, a lista de bloqueio e a pausa continuam
          valendo.
        </p>
        <div className="grid gap-4 md:grid-cols-2">
          <div className="space-y-2">
            <Label htmlFor="chip-router-agent">Agente para chip sem agente</Label>
            <Select value={agentId} onValueChange={setAgentId} disabled={!canManage}>
              <SelectTrigger id="chip-router-agent">
                <SelectValue placeholder="Escolha um agente receptivo" />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={NO_AGENT}>Nenhum (mensagem vai para o Inbox)</SelectItem>
                {(overview.agents ?? []).map((agent) => (
                  <SelectItem key={agent.id} value={agent.id}>
                    {agent.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-2">
            <Label htmlFor="chip-router-message">Mensagem de continuidade</Label>
            <Textarea
              id="chip-router-message"
              value={message}
              maxLength={500}
              disabled={!canManage}
              onChange={(event) => setMessage(event.target.value)}
            />
          </div>
        </div>
        {canManage ? (
          <div className="flex flex-wrap items-end gap-3">
            <div className="min-w-64 flex-1 space-y-2">
              <Label htmlFor="chip-router-reason">Motivo</Label>
              <Input
                id="chip-router-reason"
                value={reason}
                onChange={(event) => setReason(event.target.value)}
                placeholder="Ex.: SPIN atende os chips novos"
              />
            </div>
            <Button onClick={() => void save()} disabled={saving}>
              Salvar roteador
            </Button>
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">
            Só o dono (Diretoria no EVA Flow) altera o roteador.
          </p>
        )}
      </CardContent>
    </Card>
  );
}
