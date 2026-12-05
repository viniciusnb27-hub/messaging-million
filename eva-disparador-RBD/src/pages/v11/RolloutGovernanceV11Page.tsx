import { useMemo, useState } from "react";
import { RadioTower } from "lucide-react";
import { useMutation } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader, SurfaceHint } from "@/components/eva";
import { OperatingWorkspacePage } from "@/components/eva/OperatingWorkspacePage";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { fetchEvaProductByCode } from "@/lib/eva/operating-core";
import { createRpcCaller } from "@/lib/eva/rpc";
import { describeError } from "@/lib/eva/conversation-errors";

const rpc = createRpcCaller("eva_rpc_failed");

export default function RolloutGovernanceV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const [productCode, setProductCode] = useState("MOBIMEDICAL");
  const [controlKey, setControlKey] = useState("");
  const [mode, setMode] = useState("SHADOW");
  const [percent, setPercent] = useState("10");
  const [reason, setReason] = useState("");
  const allowedModes = useMemo(() => ["OFF", "SHADOW", "FAKE", "CANARY"], []);

  const save = useMutation({
    mutationFn: async () => {
      if (!empresaId || !controlKey.trim() || !reason.trim())
        throw new Error("Controle e motivo são obrigatórios.");
      if (!allowedModes.includes(mode))
        throw new Error("Use OFF, SHADOW, FAKE ou CANARY nesta superfície.");
      const product = await fetchEvaProductByCode(productCode);
      if (!product?.id) throw new Error("Produto indisponível.");
      return rpc("eva_effect_switch_set", {
        p_empresa_id: empresaId,
        p_product_id: product.id,
        p_effect_key: controlKey.trim(),
        p_mode: mode,
        p_canary_percent: mode === "CANARY" ? Number(percent) : 0,
        p_reason: reason.trim(),
      });
    },
  });

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Governança"
        title="Rollout e switchboard"
        description="Configuração governada de etapas de rollout. Esta superfície trabalha apenas com estados preparatórios e de teste controlado; mudanças finais continuam separadas dos ajustes cotidianos."
      />
      <GlassCard className="space-y-4 p-5">
        <div className="grid gap-3 md:grid-cols-2">
          <Input
            value={productCode}
            onChange={(event) => setProductCode(event.target.value.toUpperCase())}
            placeholder="Produto"
            aria-label="Produto"
          />
          <Input
            value={controlKey}
            onChange={(event) => setControlKey(event.target.value)}
            placeholder="Chave do controle"
            aria-label="Chave do controle"
          />
        </div>
        <div className="grid gap-3 md:grid-cols-2">
          <Input
            value={mode}
            onChange={(event) => setMode(event.target.value.toUpperCase())}
            placeholder="OFF / SHADOW / FAKE / CANARY"
            aria-label="Modo do controle"
          />
          <Input
            value={percent}
            onChange={(event) => setPercent(event.target.value)}
            inputMode="numeric"
            placeholder="Percentual do teste controlado"
            aria-label="Percentual do teste controlado"
          />
        </div>
        <Textarea
          value={reason}
          onChange={(event) => setReason(event.target.value)}
          placeholder="Motivo e referência de rollback"
          aria-label="Motivo e referência de rollback"
        />
        <Button onClick={() => save.mutate()} disabled={save.isPending}>
          <RadioTower className="mr-2 size-4" />
          Salvar estado
        </Button>
        {save.error ? (
          <p className="text-sm text-destructive">
            {describeError(save.error, "Não foi possível concluir.")}
          </p>
        ) : null}
        <SurfaceHint
          title="Separação de responsabilidades"
          description="A configuração desta tela não substitui os controles de integração, autorização, provedor ou versão."
        />
      </GlassCard>
      <OperatingWorkspacePage
        config={{
          workspace: "governance.rollout",
          title: "Histórico de rollout",
          description: "Decisões, ações e evidências relacionadas ao rollout.",
          createCommandType: "governance.rollout-note.upsert",
          aggregateType: "governance.rollout",
          createLabel: "Registrar evidência",
        }}
      />
    </div>
  );
}
