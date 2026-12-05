import { useCallback, useEffect, useMemo, useState } from "react";
import { toast } from "sonner";
import { Smartphone } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { EmptyState, ErrorState } from "@/components/eva";
import {
  advanceChipRun,
  cancelChipRun,
  CHIP_STATUS_LABELS,
  CHIP_STATUS_TONE,
  fetchChipPipelineOverview,
  formatCentsBRL,
  planChips,
  runActionLabel,
  setChipBudget,
  WAITING_LABELS,
  type ChipPipelineOverview,
  type ChipRun,
} from "@/lib/eva/chip-pipeline-client";
import { describeError } from "@/lib/eva/conversation-errors";

type Product = { id: string; code: string; name: string };
// eva_products and agents.empresa_id are not in the generated client types yet
// (same cast DevicesPage uses for its RPCs).
const db = supabase as unknown as {
  from: (table: string) => {
    select: (columns: string) => {
      eq: (column: string, value: string) => Promise<{ data: unknown[] | null }>;
    };
  };
};
type Agent = { id: string; name: string; type: string | null; status: string | null };

const toneClass: Record<string, string> = {
  neutral: "bg-muted text-muted-foreground",
  warning: "bg-warning/15 text-warning",
  success: "bg-success/15 text-success",
  danger: "bg-destructive/15 text-destructive",
};

function reaisToCents(value: string): number {
  const normalized = value.replace(/\./g, "").replace(",", ".").trim();
  const parsed = Number(normalized);
  return Number.isFinite(parsed) ? Math.round(parsed * 100) : 0;
}

/**
 * Compra e preparo de chips pela Salvy: orçamento (limite de gasto e chips por mês), o botão
 * de desligar, o planejamento e as etapas de cada chip. Vive no cartão da Salvy em Integrações;
 * a tela Chips só mostra os chips prontos e aponta para cá.
 */
export function SalvyChipPlanPanel() {
  const { user } = useAuthStore();
  const empresaId = user ? getSelectedEmpresaId(user.id) : null;

  const [overview, setOverview] = useState<ChipPipelineOverview | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [products, setProducts] = useState<Product[]>([]);
  const [agents, setAgents] = useState<Agent[]>([]);
  const [busyRun, setBusyRun] = useState<string | null>(null);
  const [lastQr, setLastQr] = useState<{
    runId: string;
    qrCode: string | null;
    pairCode: string | null;
  } | null>(null);

  // Budget form
  const [enabled, setEnabled] = useState(false);
  const [productId, setProductId] = useState("");
  const [maxNumbers, setMaxNumbers] = useState("3");
  const [maxCost, setMaxCost] = useState("300,00");
  const [unitCost, setUnitCost] = useState("100,00");
  const [dailyLimit, setDailyLimit] = useState("20");
  const [budgetReason, setBudgetReason] = useState("");
  const [savingBudget, setSavingBudget] = useState(false);

  // Plan form
  const [count, setCount] = useState("1");
  const [areaCode, setAreaCode] = useState("41");
  const [agentId, setAgentId] = useState<string>("");
  const [planReason, setPlanReason] = useState("");
  const [planning, setPlanning] = useState(false);

  const load = useCallback(async () => {
    if (!empresaId) {
      setLoading(false);
      setLoadError("Selecione uma operação (empresa) antes de abrir o orçamento de chips.");
      return;
    }
    setLoading(true);
    try {
      const [data, productRows, agentRows] = await Promise.all([
        fetchChipPipelineOverview(empresaId),
        db.from("eva_products").select("id,code,name").eq("status", "active"),
        db.from("agents").select("id,name,type,status").eq("empresa_id", empresaId),
      ]);
      setOverview(data);
      setProducts(((productRows.data as Product[] | null) ?? []).filter((row) => row.id));
      setAgents(((agentRows.data as Agent[] | null) ?? []).filter((row) => row.id));
      if (data.budget) {
        setEnabled(data.budget.enabled);
        setProductId(data.budget.productId);
        setMaxNumbers(String(data.budget.maxNumbersPerMonth));
        setMaxCost((data.budget.maxMonthlyCostCents / 100).toFixed(2).replace(".", ","));
        setUnitCost((data.budget.unitCostCents / 100).toFixed(2).replace(".", ","));
        setDailyLimit(String(data.budget.defaultDailyLimit));
        setBudgetReason(data.budget.reason);
      }
      setLoadError(null);
    } catch (error) {
      setLoadError(describeError(error, "Não foi possível carregar o orçamento de chips."));
    } finally {
      setLoading(false);
    }
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  const budget = overview?.budget ?? null;
  const canManage = overview?.ownerCanManage === true;
  const activeRuns = useMemo(
    () => (overview?.runs ?? []).filter((run) => run.status !== "cancelled"),
    [overview],
  );

  const saveBudget = async (nextEnabled: boolean) => {
    if (!empresaId) return;
    if (!productId) return toast.error("Escolha o produto do orçamento.");
    if (!budgetReason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setSavingBudget(true);
    try {
      await setChipBudget({
        empresaId,
        productId,
        enabled: nextEnabled,
        maxNumbersPerMonth: Number(maxNumbers) || 0,
        maxMonthlyCostCents: reaisToCents(maxCost),
        unitCostCents: reaisToCents(unitCost),
        defaultDailyLimit: Number(dailyLimit) || 20,
        reason: budgetReason.trim(),
      });
      toast.success(
        nextEnabled ? "Orçamento gravado e ligado." : "Orçamento gravado. Tudo desligado.",
      );
      setEnabled(nextEnabled);
      await load();
    } catch (error) {
      toast.error(describeError(error, "Não foi possível gravar o orçamento."));
    } finally {
      setSavingBudget(false);
    }
  };

  const submitPlan = async () => {
    if (!empresaId) return;
    if (!planReason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setPlanning(true);
    try {
      const result = await planChips({
        empresaId,
        count: Number(count) || 1,
        areaCode: areaCode.trim(),
        agentId: agentId || null,
        reason: planReason.trim(),
      });
      toast.success(
        `${result.runIds.length} chip(s) na fila. Usados no mês: ${result.usedThisMonth} de ${result.maxNumbersPerMonth}.`,
      );
      setPlanReason("");
      await load();
    } catch (error) {
      toast.error(describeError(error, "Não foi possível planejar."));
    } finally {
      setPlanning(false);
    }
  };

  const advance = async (run: ChipRun) => {
    if (!empresaId) return;
    setBusyRun(run.id);
    try {
      const result = await advanceChipRun(empresaId, run.id);
      if (result.waitingFor) {
        toast.info(WAITING_LABELS[result.waitingFor] ?? `Aguardando: ${result.waitingFor}`);
      } else if (result.qrCode || result.pairCode) {
        setLastQr({
          runId: run.id,
          qrCode: result.qrCode ?? null,
          pairCode: result.pairCode ?? null,
        });
        toast.success('QR Code gerado. Leia no celular e depois clique em "Conferir conexão".');
      } else {
        toast.success(`Etapa concluída: ${CHIP_STATUS_LABELS[result.run?.status ?? run.status]}`);
      }
      await load();
    } catch (error) {
      toast.error(describeError(error, "Não foi possível avançar."));
    } finally {
      setBusyRun(null);
    }
  };

  const cancel = async (run: ChipRun) => {
    if (!empresaId) return;
    const reason = window.prompt("Motivo do cancelamento (fica no histórico):", "");
    if (!reason || !reason.trim()) return;
    setBusyRun(run.id);
    try {
      await cancelChipRun(empresaId, run.id, reason.trim());
      toast.success(
        "Chip cancelado. Se o número já foi pedido à Salvy, ele continua cobrado no mês.",
      );
      await load();
    } catch (error) {
      toast.error(describeError(error, "Não foi possível cancelar."));
    } finally {
      setBusyRun(null);
    }
  };

  return (
    <div className="space-y-6">
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-3">
        <div>
          <dt className="text-xs text-muted-foreground">Orçamento</dt>
          <dd className="text-sm font-medium">
            {budget ? (budget.enabled ? "Ligado" : "Desligado") : "Não definido"}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">Chips no mês</dt>
          <dd className="text-sm font-medium">
            {budget ? `${budget.usedThisMonth} de ${budget.maxNumbersPerMonth}` : "—"}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">Criação do WhatsApp</dt>
          <dd className="text-sm font-medium">
            {overview?.providerStepsEnabled ? "Liberada" : "Bloqueada"}
          </dd>
        </div>
      </dl>

      {loading ? (
        <div className="flex justify-center py-12">
          <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        </div>
      ) : loadError ? (
        <ErrorState
          code="ORÇAMENTO DE CHIPS"
          title="Não foi possível carregar o orçamento de chips"
          description={loadError}
          actions={[{ label: "Tentar novamente", onClick: () => void load() }]}
        />
      ) : (
        <>
          <Card>
            <CardHeader>
              <CardTitle className="flex items-center justify-between gap-4">
                <span>Orçamento e botão de desligar</span>
                {budget ? (
                  <Badge className={toneClass[budget.enabled ? "success" : "danger"]}>
                    {budget.enabled ? "Ligado" : "Desligado"}
                  </Badge>
                ) : null}
              </CardTitle>
            </CardHeader>
            <CardContent className="space-y-4">
              {!canManage ? (
                <p className="text-sm text-muted-foreground">
                  Só o dono ou a Diretoria altera o orçamento. Você pode acompanhar os chips abaixo.
                </p>
              ) : null}
              <div className="grid gap-4 md:grid-cols-3">
                <div className="space-y-2">
                  <Label>Produto</Label>
                  <Select value={productId} onValueChange={setProductId} disabled={!canManage}>
                    <SelectTrigger>
                      <SelectValue placeholder="Escolha o produto" />
                    </SelectTrigger>
                    <SelectContent>
                      {products.map((product) => (
                        <SelectItem key={product.id} value={product.id}>
                          {product.name}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-2">
                  <Label htmlFor="chip-max-numbers">Máximo de chips por mês</Label>
                  <Input
                    id="chip-max-numbers"
                    inputMode="numeric"
                    value={maxNumbers}
                    onChange={(e) => setMaxNumbers(e.target.value)}
                    disabled={!canManage}
                  />
                </div>
                <div className="space-y-2">
                  <Label htmlFor="chip-max-cost">Custo máximo por mês (R$)</Label>
                  <Input
                    id="chip-max-cost"
                    inputMode="decimal"
                    value={maxCost}
                    onChange={(e) => setMaxCost(e.target.value)}
                    disabled={!canManage}
                  />
                </div>
                <div className="space-y-2">
                  <Label htmlFor="chip-unit-cost">Custo de um número Salvy (R$/mês)</Label>
                  <Input
                    id="chip-unit-cost"
                    inputMode="decimal"
                    value={unitCost}
                    onChange={(e) => setUnitCost(e.target.value)}
                    disabled={!canManage}
                  />
                </div>
                <div className="space-y-2">
                  <Label htmlFor="chip-daily-limit">
                    Limite diário inicial por chip (aquecimento)
                  </Label>
                  <Input
                    id="chip-daily-limit"
                    inputMode="numeric"
                    value={dailyLimit}
                    onChange={(e) => setDailyLimit(e.target.value)}
                    disabled={!canManage}
                  />
                  <p className="text-xs text-muted-foreground">
                    Sugestão: 20 na primeira semana. Nunca o padrão de 200.
                  </p>
                </div>
                <div className="space-y-2">
                  <Label htmlFor="chip-budget-reason">Motivo</Label>
                  <Input
                    id="chip-budget-reason"
                    value={budgetReason}
                    onChange={(e) => setBudgetReason(e.target.value)}
                    placeholder="Ex.: 3 chips para o piloto de outubro"
                    disabled={!canManage}
                  />
                </div>
              </div>
              {canManage ? (
                <div className="flex flex-wrap items-center gap-3">
                  <div className="flex items-center gap-2">
                    <Switch
                      checked={enabled}
                      onCheckedChange={(value) => void saveBudget(value)}
                      disabled={savingBudget}
                    />
                    <span className="text-sm">
                      {enabled ? "Orçamento ligado" : "Orçamento desligado (nada acontece)"}
                    </span>
                  </div>
                  <Button onClick={() => void saveBudget(enabled)} disabled={savingBudget}>
                    Gravar orçamento
                  </Button>
                  {enabled ? (
                    <Button
                      variant="destructive"
                      onClick={() => void saveBudget(false)}
                      disabled={savingBudget}
                    >
                      Desligar tudo
                    </Button>
                  ) : null}
                </div>
              ) : null}
            </CardContent>
          </Card>

          {canManage && budget?.enabled ? (
            <Card>
              <CardHeader>
                <CardTitle>Planejar chips</CardTitle>
              </CardHeader>
              <CardContent className="space-y-4">
                <div className="grid gap-4 md:grid-cols-4">
                  <div className="space-y-2">
                    <Label htmlFor="chip-count">Quantos</Label>
                    <Input
                      id="chip-count"
                      inputMode="numeric"
                      value={count}
                      onChange={(e) => setCount(e.target.value)}
                    />
                  </div>
                  <div className="space-y-2">
                    <Label htmlFor="chip-ddd">DDD</Label>
                    <Input
                      id="chip-ddd"
                      inputMode="numeric"
                      value={areaCode}
                      onChange={(e) => setAreaCode(e.target.value)}
                    />
                  </div>
                  <div className="space-y-2">
                    <Label>Agente de destino</Label>
                    <Select value={agentId} onValueChange={setAgentId}>
                      <SelectTrigger>
                        <SelectValue placeholder="Escolha o agente" />
                      </SelectTrigger>
                      <SelectContent>
                        {agents.map((agent) => (
                          <SelectItem key={agent.id} value={agent.id}>
                            {agent.name}
                            {agent.type ? ` (${agent.type})` : ""}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                  </div>
                  <div className="space-y-2">
                    <Label htmlFor="chip-plan-reason">Motivo</Label>
                    <Input
                      id="chip-plan-reason"
                      value={planReason}
                      onChange={(e) => setPlanReason(e.target.value)}
                      placeholder="Ex.: campanha MEI Curitiba"
                    />
                  </div>
                </div>
                <p className="text-sm text-muted-foreground">
                  Planejar só põe o chip na fila. O número é pedido à Salvy na primeira etapa e
                  ainda precisa da sua confirmação (ou de outra pessoa da diretoria) e da execução
                  em Integrações → Salvy. Sugestão: 1 chip de teste por 7 dias antes de pedir
                  vários.
                </p>
                <Button onClick={() => void submitPlan()} disabled={planning}>
                  Planejar {count || 1} chip(s)
                </Button>
              </CardContent>
            </Card>
          ) : null}

          {lastQr?.qrCode || lastQr?.pairCode ? (
            <Card>
              <CardHeader>
                <CardTitle>Leia no celular</CardTitle>
              </CardHeader>
              <CardContent className="flex flex-wrap items-center gap-6">
                {lastQr.qrCode ? (
                  <img
                    src={lastQr.qrCode}
                    alt="QR Code do WhatsApp"
                    className="h-56 w-56 rounded border"
                  />
                ) : null}
                {lastQr.pairCode ? (
                  <div>
                    <p className="text-sm text-muted-foreground">Código de pareamento</p>
                    <p className="font-mono text-2xl">{lastQr.pairCode}</p>
                  </div>
                ) : null}
                <p className="max-w-md text-sm text-muted-foreground">
                  No WhatsApp do celular: Aparelhos conectados → Conectar aparelho. Depois clique em
                  "Conferir conexão" no chip.
                </p>
              </CardContent>
            </Card>
          ) : null}

          {activeRuns.length === 0 ? (
            <EmptyState
              icon={Smartphone}
              title="Nenhum chip na fila de compra"
              description={
                budget?.enabled
                  ? 'Use "Planejar chips" para colocar o primeiro na fila.'
                  : "Ligue o orçamento para começar."
              }
            />
          ) : (
            <Card>
              <CardHeader>
                <CardTitle>Chips em preparo</CardTitle>
              </CardHeader>
              <CardContent className="space-y-3">
                {activeRuns.map((run) => {
                  const action = runActionLabel(run.status);
                  const agent = agents.find((row) => row.id === run.agentId);
                  return (
                    <div
                      key={run.id}
                      className="flex flex-wrap items-center justify-between gap-3 rounded-lg border p-3"
                    >
                      <div className="space-y-1">
                        <div className="flex flex-wrap items-center gap-2">
                          <span className="font-medium">{run.displayName}</span>
                          <Badge className={toneClass[CHIP_STATUS_TONE[run.status]]}>
                            {CHIP_STATUS_LABELS[run.status]}
                          </Badge>
                          {run.phoneSuffix ? (
                            <span className="text-xs text-muted-foreground">
                              final {run.phoneSuffix}
                            </span>
                          ) : null}
                        </div>
                        <p className="text-xs text-muted-foreground">
                          DDD {run.areaCode} · limite inicial {run.dailyLimit}/dia · agente{" "}
                          {agent?.name ?? "não definido"}
                          {run.stepErrorCode ? ` · último erro: ${run.stepErrorCode}` : ""}
                        </p>
                      </div>
                      {canManage ? (
                        <div className="flex gap-2">
                          {action ? (
                            <Button
                              size="sm"
                              onClick={() => void advance(run)}
                              disabled={busyRun === run.id}
                            >
                              {action}
                            </Button>
                          ) : null}
                          {run.status !== "assigned" && run.status !== "failed" ? (
                            <Button
                              size="sm"
                              variant="outline"
                              onClick={() => void cancel(run)}
                              disabled={busyRun === run.id}
                            >
                              Cancelar
                            </Button>
                          ) : null}
                        </div>
                      ) : null}
                    </div>
                  );
                })}
              </CardContent>
            </Card>
          )}
        </>
      )}
    </div>
  );
}
