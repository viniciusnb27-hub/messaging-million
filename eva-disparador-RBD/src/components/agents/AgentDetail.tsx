import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { ArrowLeft, Pencil, Save, Smartphone, TestTube } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, StatusBadge } from "@/components/eva";
import { describeError } from "@/lib/eva/conversation-errors";
import { agentFunctionLabel, agentStatusLabel, isAgentOn } from "@/lib/eva/agents-view";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { AgentPowerButton, PromptAssistant } from "@/components/agents/AgentNaturalEditor";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { PAPEIS, isPapel, publicosErrorText, setAgentGroup } from "@/lib/eva/publicos";
import { VersionList } from "@/components/eva/fluxos/VersionList";
import {
  fetchAgentVersions,
  fetchOverview,
  restoreAgentPrompt,
  robotErrorText,
  snapshotAgentPrompt,
  type VersionRow,
} from "@/lib/eva/agentes-unificados";
import {
  AGENTES_EDITOR_NATURAL_FLAG,
  fetchPowerLast,
  type PowerLast,
} from "@/lib/eva/agents-natural";

type DeviceOption = { id: string; name: string | null; phone_number: string | null };
type PoolEntry = { device_id: string; weight: number; daily_limit: number };

type Props = {
  agentId: string;
  onBack: () => void;
  onChanged: () => void;
  /** Chamado depois de salvar um texto novo (a aba Fluxos registra a versão). */
  onPromptSaved?: (next: string, previous: string) => void;
};

export function AgentDetail({ agentId, onBack, onChanged, onPromptSaved }: Props) {
  const [loading, setLoading] = useState(true);
  const [missing, setMissing] = useState(false);
  const [saving, setSaving] = useState(false);
  const [type, setType] = useState("receptive");
  const [status, setStatus] = useState("paused");
  const [name, setName] = useState("");
  const [prompt, setPrompt] = useState("");
  const [initialPrompt, setInitialPrompt] = useState("");
  const [devices, setDevices] = useState<DeviceOption[]>([]);
  const [pool, setPool] = useState<PoolEntry[]>([]);
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  // Flag eva.agentes_editor_natural: desligados visíveis, Ligar/Desligar da Diretoria, pedido em
  // linguagem natural e histórico de versões. Sem a flag a tela é a de sempre.
  const natural = hasEvaV11Flag(runtime.data, AGENTES_EDITOR_NATURAL_FLAG);
  const owner = natural && runtime.data?.ownerCLevel === true && Boolean(empresaId);
  // Grupo do agente (Venda, Suporte, Pós-venda): só a Diretoria troca.
  const groupOwner = runtime.data?.ownerCLevel === true && Boolean(empresaId);
  const [group, setGroup] = useState<string>("");
  const [powerLast, setPowerLast] = useState<PowerLast | undefined>(undefined);
  const [versions, setVersions] = useState<VersionRow[]>([]);
  const [versionBusy, setVersionBusy] = useState(false);

  const loadOwnerExtras = async () => {
    if (!owner || !empresaId) return;
    try {
      const [last, ver] = await Promise.all([
        fetchPowerLast(empresaId),
        onPromptSaved ? Promise.resolve(null) : fetchAgentVersions(empresaId, agentId),
      ]);
      setPowerLast(last[agentId]);
      if (ver) setVersions(ver.versions);
    } catch {
      /* sem permissão ou sem rede: o resto da tela continua funcionando */
    }
  };

  const load = async () => {
    const { data: agent } = await supabase
      .from("agents")
      .select("id, name, type, status, prompt_compiled")
      .eq("id", agentId)
      .maybeSingle();
    if (!agent || (agent.status === "inactive" && !natural)) {
      setMissing(true);
      setLoading(false);
      return;
    }
    const [{ data: poolRows }, { data: deviceRows }] = await Promise.all([
      supabase
        .from("agent_devices")
        .select("device_id, weight, daily_limit")
        .eq("agent_id", agentId)
        .eq("lifecycle", "active"),
      supabase.from("devices").select("id, name, phone_number").order("name"),
    ]);
    setName(agent.name);
    setType(agent.type);
    setStatus(agent.status);
    setPrompt(agent.prompt_compiled ?? "");
    setInitialPrompt(agent.prompt_compiled ?? "");
    setPool(
      (poolRows ?? []).map((r) => ({
        device_id: r.device_id,
        weight: Number(r.weight ?? 1),
        daily_limit: Number(r.daily_limit ?? 200),
      })),
    );
    setDevices((deviceRows ?? []) as DeviceOption[]);
    setLoading(false);
  };

  useEffect(() => {
    if (runtime.isLoading) return;
    void load();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [agentId, runtime.isLoading, natural]);

  useEffect(() => {
    void loadOwnerExtras();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [agentId, owner, empresaId]);

  useEffect(() => {
    if (!groupOwner || !empresaId) return;
    let alive = true;
    fetchOverview(empresaId)
      .then((ov) => {
        if (alive) setGroup(ov.agents.find((a) => a.id === agentId)?.roleGroup ?? "");
      })
      .catch(() => undefined);
    return () => {
      alive = false;
    };
  }, [groupOwner, empresaId, agentId]);

  const changeGroup = async (next: string) => {
    if (!empresaId || !isPapel(next)) return;
    const previous = group;
    setGroup(next);
    try {
      await setAgentGroup(empresaId, agentId, next);
      toast.success("Grupo do agente salvo.");
      onChanged();
    } catch (e) {
      setGroup(previous);
      toast.error(publicosErrorText(e));
    }
  };

  const on = isAgentOn({ status });
  const canSwitch = type === "receptive";

  const toggleChip = (deviceId: string, checked: boolean) => {
    setPool((current) =>
      checked
        ? [...current, { device_id: deviceId, weight: 1, daily_limit: 200 }]
        : current.filter((entry) => entry.device_id !== deviceId),
    );
  };

  const toggleOnOff = async (next: boolean) => {
    if (!canSwitch) {
      toast.error("Agentes de venda só trabalham dentro de campanhas aprovadas.");
      return;
    }
    if (next && pool.length > 0) {
      const { data: conflicts } = await supabase
        .from("agent_devices")
        .select("agent_id, agents!inner(id, name, status)")
        .in(
          "device_id",
          pool.map((p) => p.device_id),
        )
        .neq("agent_id", agentId);
      const active = (conflicts ?? []).find(
        (r: { agents?: { status?: string } | null }) => r.agents?.status === "active",
      ) as { agents?: { name?: string } } | undefined;
      if (active) {
        toast.error(`Um dos chips já tem outro agente ligado: ${active.agents?.name ?? ""}`);
        return;
      }
    }
    const { error } = await supabase.rpc("set_receptive_agent_reply_state", {
      p_agent_id: agentId,
      p_paused: !next,
    });
    if (error) {
      toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
      return;
    }
    setStatus(next ? "active" : "paused");
    toast.success(next ? "Agente ligado" : "Agente desligado");
    onChanged();
  };

  const save = async () => {
    if (!name.trim()) {
      toast.error("O nome do agente é obrigatório.");
      return;
    }
    setSaving(true);
    try {
      const update: { name: string; prompt_compiled?: string; custom_prompt_enabled?: boolean } = {
        name: name.trim(),
      };
      if (prompt !== initialPrompt) {
        update.prompt_compiled = prompt;
        update.custom_prompt_enabled = true;
      }
      const { error } = await supabase.from("agents").update(update).eq("id", agentId);
      if (error) throw error;
      const { error: poolError } = await supabase.rpc("save_agent_device_pool", {
        p_agent_id: agentId,
        p_devices: pool,
      });
      if (poolError) throw poolError;
      if (prompt !== initialPrompt) {
        onPromptSaved?.(prompt, initialPrompt);
        if (owner && empresaId && !onPromptSaved) {
          try {
            await snapshotAgentPrompt(empresaId, agentId, prompt, initialPrompt);
            await loadOwnerExtras();
          } catch {
            toast.error("O texto foi salvo, mas a versão não foi registrada.");
          }
        }
      }
      setInitialPrompt(prompt);
      toast.success("Agente salvo");
      onChanged();
    } catch (e) {
      toast.error(describeError(e, "Não foi possível salvar. Tente de novo."));
    } finally {
      setSaving(false);
    }
  };

  const restoreVersion = async (version: number) => {
    if (!empresaId) return;
    setVersionBusy(true);
    try {
      await restoreAgentPrompt(empresaId, agentId, version);
      toast.success(`Voltou para a versão ${version}.`);
      await load();
      await loadOwnerExtras();
      onChanged();
    } catch (e) {
      toast.error(robotErrorText(e));
    } finally {
      setVersionBusy(false);
    }
  };

  if (loading) {
    return (
      <GlassCard className="flex justify-center py-16">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </GlassCard>
    );
  }

  if (missing) {
    return (
      <GlassCard className="space-y-3 p-6">
        <p className="font-medium">Este agente não está mais disponível.</p>
        <Button variant="outline" onClick={onBack}>
          <ArrowLeft className="mr-2 h-4 w-4" /> Voltar para Agentes
        </Button>
      </GlassCard>
    );
  }

  return (
    <div className="space-y-5" data-testid="agent-detail">
      <Button variant="ghost" size="sm" onClick={onBack} className="-ml-2">
        <ArrowLeft className="mr-2 h-4 w-4" /> Todos os agentes
      </Button>

      <GlassCard className="flex flex-col gap-4 p-5 sm:flex-row sm:items-center sm:justify-between">
        <div className="min-w-0 space-y-1">
          <p className="text-sm text-muted-foreground">{agentFunctionLabel(type)}</p>
          <StatusBadge tone={on ? "success" : "neutral"}>
            {agentStatusLabel({ status })}
          </StatusBadge>
          {groupOwner ? (
            <div className="flex items-center gap-2 pt-1" data-testid="agent-group">
              <Label htmlFor="agent-group-select" className="text-sm">
                Grupo
              </Label>
              <Select value={group} onValueChange={(v) => void changeGroup(v)}>
                <SelectTrigger id="agent-group-select" className="w-56">
                  <SelectValue placeholder="Sem grupo" />
                </SelectTrigger>
                <SelectContent>
                  {PAPEIS.map((g) => (
                    <SelectItem key={g.value} value={g.value}>
                      {g.label}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          ) : null}
        </div>
        {owner && empresaId ? (
          <AgentPowerButton
            empresaId={empresaId}
            agentId={agentId}
            type={type}
            on={on}
            last={powerLast}
            onChanged={(nextOn) => {
              setStatus(nextOn ? "active" : "paused");
              void loadOwnerExtras();
              onChanged();
            }}
          />
        ) : (
          <div className="flex items-center gap-3">
            <Label htmlFor="agent-on" className="text-sm">
              {on ? "Ligado" : "Desligado"}
            </Label>
            <Switch
              id="agent-on"
              checked={on}
              disabled={!canSwitch}
              onCheckedChange={(v) => void toggleOnOff(v)}
              aria-label="Ligar ou desligar o agente"
            />
          </div>
        )}
      </GlassCard>

      <GlassCard className="space-y-5 p-5">
        <div className="space-y-2">
          <Label htmlFor="agent-name">Nome</Label>
          <Input id="agent-name" value={name} onChange={(e) => setName(e.target.value)} />
        </div>
        <div className="space-y-2">
          <Label htmlFor="agent-prompt">Instruções do agente</Label>
          <Textarea
            id="agent-prompt"
            rows={12}
            value={prompt}
            onChange={(e) => setPrompt(e.target.value)}
            placeholder="Como o agente deve conversar, o que oferece e quando passa para uma pessoa."
          />
        </div>
        {owner && empresaId ? (
          <PromptAssistant
            empresaId={empresaId}
            agentId={agentId}
            currentPrompt={prompt}
            onUse={setPrompt}
          />
        ) : null}
        <fieldset className="space-y-2">
          <legend className="text-sm font-medium">Chips do agente</legend>
          {devices.length === 0 ? (
            <p className="text-sm text-muted-foreground">Nenhum chip cadastrado ainda.</p>
          ) : (
            <ul className="grid gap-2 sm:grid-cols-2">
              {devices.map((d) => {
                const checked = pool.some((p) => p.device_id === d.id);
                return (
                  <li key={d.id}>
                    <label className="flex min-h-11 cursor-pointer items-center gap-3 rounded-xl border border-border/60 px-3 py-2">
                      <input
                        type="checkbox"
                        className="size-4"
                        checked={checked}
                        onChange={(e) => toggleChip(d.id, e.target.checked)}
                      />
                      <Smartphone className="size-4 shrink-0 text-muted-foreground" />
                      <span className="min-w-0 truncate text-sm">
                        {d.name || "Chip"}
                        {d.phone_number ? ` · ${d.phone_number}` : ""}
                      </span>
                    </label>
                  </li>
                );
              })}
            </ul>
          )}
        </fieldset>
        <div className="flex flex-wrap gap-2">
          <Button onClick={() => void save()} disabled={saving}>
            <Save className="mr-2 h-4 w-4" />
            {saving ? "Salvando…" : "Salvar"}
          </Button>
          <Button variant="outline" asChild>
            <Link to={`/agents/${agentId}/simulator`}>
              <TestTube className="mr-2 h-4 w-4" /> Testar conversa
            </Link>
          </Button>
          <Button variant="outline" asChild>
            <Link to={`/agents/${agentId}/edit`}>
              <Pencil className="mr-2 h-4 w-4" /> Configuração completa
            </Link>
          </Button>
        </div>
      </GlassCard>
      {owner && !onPromptSaved ? (
        <GlassCard className="space-y-3 p-5" data-testid="agent-versions">
          <h3 className="text-sm font-medium">Versões do texto</h3>
          <VersionList
            versions={versions}
            busy={versionBusy}
            onRestore={(v) => void restoreVersion(v)}
          />
        </GlassCard>
      ) : null}
    </div>
  );
}
