import { useState } from "react";
import { Building2 } from "lucide-react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { OperatingWorkspacePage } from "@/components/eva/OperatingWorkspacePage";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { createRpcCaller } from "@/lib/eva/rpc";
import { describeError } from "@/lib/eva/conversation-errors";
import { parseMoneyToCents } from "@/lib/eva/revenda-share-view";

const rpc = createRpcCaller("eva_rpc_failed");

function currentMonth() {
  const now = new Date();
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-01`;
}

export default function IntercompanyControlV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const queryClient = useQueryClient();
  const [counterparty, setCounterparty] = useState("");
  const [period, setPeriod] = useState(currentMonth());
  const [reference, setReference] = useState("");
  const [amount, setAmount] = useState("");
  const [reason, setReason] = useState("");

  const pair = useMutation({
    mutationFn: async () => {
      if (!empresaId || !counterparty || !reference.trim() || !reason.trim()) {
        throw new Error("Preencha empresa contraparte, referência e motivo.");
      }
      const cents = parseMoneyToCents(amount);
      if (cents === null || cents <= 0) throw new Error("Valor inválido.");
      return rpc("eva_intercompany_pair_upsert", {
        p_empresa_id: empresaId,
        p_counterparty_empresa_id: counterparty,
        p_period_month: period,
        p_source_reference: reference.trim(),
        p_amount_cents: cents,
        p_reason: reason.trim(),
      });
    },
    onSuccess: () =>
      queryClient.invalidateQueries({
        queryKey: ["eva-operating-workspace", empresaId, "finance.intercompany"],
      }),
  });

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Financeiro"
        title="Intercompany bilateral"
        description="Cria os dois lados do controle na mesma transação e exige autoridade nas duas empresas. O Finance V11 continua sendo a fonte dos realizados."
      />
      <GlassCard className="space-y-4 p-5">
        <div className="flex items-center gap-2">
          <Building2 className="size-5 text-primary" />
          <h2 className="font-semibold">Novo par bilateral</h2>
        </div>
        <div className="grid gap-3 md:grid-cols-2">
          <Input
            value={counterparty}
            onChange={(event) => setCounterparty(event.target.value)}
            placeholder="UUID da empresa contraparte"
            aria-label="Empresa contraparte"
          />
          <Input
            type="date"
            value={period}
            onChange={(event) => setPeriod(event.target.value)}
            aria-label="Competência"
          />
        </div>
        <div className="grid gap-3 md:grid-cols-2">
          <Input
            value={reference}
            onChange={(event) => setReference(event.target.value)}
            placeholder="Referência única"
            aria-label="Referência única"
          />
          <Input
            value={amount}
            onChange={(event) => setAmount(event.target.value)}
            inputMode="decimal"
            placeholder="Valor em R$"
            aria-label="Valor em reais"
          />
        </div>
        <Textarea
          value={reason}
          onChange={(event) => setReason(event.target.value)}
          placeholder="Motivo e documento de suporte"
          aria-label="Motivo e documento de suporte"
        />
        <Button onClick={() => pair.mutate()} disabled={pair.isPending}>
          Criar par reconciliável
        </Button>
        {pair.error ? (
          <p className="text-sm text-destructive">
            {describeError(pair.error, "Não foi possível concluir.")}
          </p>
        ) : null}
        <StatusBadge tone="info">Controle contábil</StatusBadge>
        <SurfaceHint
          title="Sem duplicidade de autoridade"
          description="A tela registra o par bilateral e sua evidência; caixa, pagamento e recebimento continuam em seus próprios fluxos financeiros."
        />
      </GlassCard>
      <OperatingWorkspacePage
        config={{
          workspace: "finance.intercompany",
          title: "Timeline intercompany",
          description: "Ações e evidências relacionadas aos controles bilaterais.",
          createCommandType: "finance.intercompany-note.upsert",
          aggregateType: "finance.intercompany",
          createLabel: "Adicionar evidência",
          supportsAmount: true,
          supportsDueDate: true,
        }}
      />
    </div>
  );
}
