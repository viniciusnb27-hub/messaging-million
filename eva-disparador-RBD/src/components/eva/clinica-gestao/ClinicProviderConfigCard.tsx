import { useState } from "react";
import { ShieldCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard } from "@/components/eva";
import type { useClinicAdmin } from "@/lib/eva/clinic-admin";

type Clinic = ReturnType<typeof useClinicAdmin>;

export function ClinicProviderConfigCard({
  productId,
  mutation,
}: {
  productId?: string;
  mutation: Clinic["configureProvider"];
}) {
  const [agentId, setAgentId] = useState("");
  const [baseUrl, setBaseUrl] = useState("");
  const [effectMode, setEffectMode] = useState<"OFF" | "SHADOW" | "ACTIVE">("OFF");
  const [reason, setReason] = useState("");

  return (
    <GlassCard className="space-y-3 p-5">
      <div className="flex items-center gap-2">
        <ShieldCheck className="size-4 text-primary" />
        <h2 className="font-semibold">Conexão com a clínica</h2>
      </div>
      <p className="text-xs text-muted-foreground">
        Nenhum token é exibido ou salvo nesta tela. O agente selecionado serve apenas como
        compatibilidade para a credencial existente.
      </p>
      <Input
        value={agentId}
        onChange={(event) => setAgentId(event.target.value)}
        placeholder="Código do agente da unidade"
      />
      <Input
        value={baseUrl}
        onChange={(event) => setBaseUrl(event.target.value)}
        placeholder="Endereço do serviço da clínica"
      />
      <select
        className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
        value={effectMode}
        onChange={(event) => setEffectMode(event.target.value as typeof effectMode)}
      >
        <option value="OFF">Desligado</option>
        <option value="SHADOW">Teste (sem efeito real)</option>
        <option value="ACTIVE">Ativo</option>
      </select>
      <Input
        value={reason}
        onChange={(event) => setReason(event.target.value)}
        placeholder="Motivo (diretoria)"
      />
      <Button
        className="w-full"
        disabled={!productId || !reason || mutation.isPending}
        onClick={() =>
          productId &&
          mutation.mutate({
            productId,
            defaultAgentId: agentId,
            baseUrl,
            enabled: effectMode !== "OFF",
            effectMode,
            reason,
          })
        }
      >
        Salvar configuração
      </Button>
    </GlassCard>
  );
}
