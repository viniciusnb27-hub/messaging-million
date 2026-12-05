import { useRef, useState } from "react";
import { CircleDollarSign, HandCoins, ShoppingCart, UsersRound } from "lucide-react";
import { GlassCard, MetricCard, StatusBadge } from "@/components/eva";
import { RevendaAddSellerDialog } from "@/components/eva/RevendaAddSellerDialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  describeRevendaError,
  useRevendaTeamPerformance,
  useSetRevendaSellerGoal,
  useSetRevendaTeamMember,
  type RevendaSellerContractType,
  type RevendaWorkspace,
} from "@/lib/eva/revenda-client";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { useAuthStore } from "@/stores/authStore";
import {
  currentPeriodMonth,
  formatCentsForInput,
  formatPeriodMonth,
  parseMoneyToCents,
  summarizeTeamPerformance,
} from "@/lib/eva/revenda-share-view";

export function FranchiseTeamPanel({
  data,
  empresaId,
}: {
  data: RevendaWorkspace;
  empresaId: string | null;
}) {
  const periodMonth = currentPeriodMonth();
  // The franchise leader sits on the own team (also sells and enters the AI rotation),
  // but is paid by the 30% share, not as CLT/MEI, and must not switch themself off here.
  const viewerId = useAuthStore((state) => state.user?.id ?? null);
  const performance = useRevendaTeamPerformance(empresaId, data.unit.id, periodMonth);
  const numbers = new Map(
    (performance.data?.sellers ?? []).map((seller) => [seller.userId, seller]),
  );
  const summary = performance.data ? summarizeTeamPerformance(performance.data) : null;
  return (
    <div className="space-y-4">
      {summary ? (
        <section className="grid gap-4 md:grid-cols-4" aria-label="Números da equipe no mês">
          <MetricCard
            label="Vendedores ativos"
            value={summary.activeSellers}
            helper={`${summary.inactiveSellers} inativo(s)`}
            icon={UsersRound}
            tone="info"
          />
          <MetricCard
            label="Leads em andamento"
            value={summary.openLeads}
            helper={`${summary.unassignedOpenLeads} sem responsável na fila`}
            icon={HandCoins}
            tone={summary.unassignedOpenLeads ? "warning" : "neutral"}
          />
          <MetricCard
            label="Vendas pagas no mês"
            value={summary.paidContractsInMonth}
            helper={formatPeriodMonth(periodMonth)}
            icon={ShoppingCart}
            tone="success"
          />
          <MetricCard
            label="Recebido no mês"
            value={formatMoneyCents(summary.receivedInMonthCents)}
            helper="Pagamentos confirmados da equipe"
            icon={CircleDollarSign}
            tone="neutral"
          />
        </section>
      ) : performance.isError ? (
        <p role="alert" className="text-sm text-muted-foreground">
          {describeRevendaError(performance.error)}
        </p>
      ) : null}
      <GlassCard className="overflow-hidden p-0">
        <div className="flex flex-wrap items-start justify-between gap-3 border-b border-border/70 px-5 py-4 sm:px-6">
          <div className="max-w-2xl">
            <h2 className="font-semibold">Equipe</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              MEI recebe comissão em toda venda paga. CLT recebe só sobre o que vender acima da meta
              do mês. Desativar tira o vendedor da fila e do rodízio da EVA; os leads dele ficam com
              ele até você redistribuir na aba Leads.
            </p>
          </div>
          <RevendaAddSellerDialog
            empresaId={empresaId}
            businessUnitId={data.unit.id}
            revendaName={data.unit.name}
            actor="leader"
          />
        </div>
        {data.sellers.length ? (
          <div className="divide-y divide-border/60">
            {data.sellers.map((seller) => {
              const row = numbers.get(seller.userId);
              const isSelf = viewerId !== null && seller.userId === viewerId;
              return (
                <div key={seller.userId} className="space-y-3 px-5 py-4 sm:px-6">
                  <div className="flex flex-wrap items-center justify-between gap-3">
                    <div className="min-w-0">
                      <p className="truncate font-medium">{seller.name}</p>
                      <p className="mt-1 text-sm text-muted-foreground">
                        {row
                          ? `${row.openLeads} lead(s) em andamento · ${row.paidContractsInMonth} venda(s) paga(s) no mês · ${formatMoneyCents(row.receivedInMonthCents)} recebido`
                          : "Números do mês indisponíveis"}
                      </p>
                    </div>
                    <div className="flex items-center gap-2">
                      <StatusBadge tone={seller.active ? "success" : "neutral"}>
                        {seller.active ? "Ativo" : "Inativo"}
                      </StatusBadge>
                      {isSelf ? null : (
                        <TeamMemberToggle
                          empresaId={empresaId}
                          businessUnitId={data.unit.id}
                          sellerUserId={seller.userId}
                          sellerName={seller.name}
                          active={seller.active}
                        />
                      )}
                    </div>
                  </div>
                  {isSelf ? (
                    <p className="text-sm text-muted-foreground">
                      Você é responsável pela franquia: também recebe leads no rodízio e ganha pela
                      participação de 30%, não como CLT ou MEI.
                    </p>
                  ) : (
                    <div className="flex flex-wrap items-end gap-4">
                      <ContractTypeControl
                        empresaId={empresaId}
                        businessUnitId={data.unit.id}
                        sellerUserId={seller.userId}
                        active={seller.active}
                        contractType={row?.contractType ?? null}
                      />
                      {row?.contractType === "CLT" ? (
                        <GoalControl
                          empresaId={empresaId}
                          businessUnitId={data.unit.id}
                          sellerUserId={seller.userId}
                          periodMonth={periodMonth}
                          goalCents={row.goalCents}
                        />
                      ) : null}
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        ) : (
          <p className="px-5 py-7 text-sm text-muted-foreground">
            Ainda não há vendedores nesta franquia. Use Adicionar à equipe.
          </p>
        )}
      </GlassCard>
    </div>
  );
}

function ContractTypeControl({
  empresaId,
  businessUnitId,
  sellerUserId,
  active,
  contractType,
}: {
  empresaId: string | null;
  businessUnitId: string;
  sellerUserId: string;
  active: boolean;
  contractType: RevendaSellerContractType | null;
}) {
  const setMember = useSetRevendaTeamMember();
  const [error, setError] = useState<string | null>(null);
  async function change(value: string) {
    if (!empresaId || (value !== "CLT" && value !== "MEI") || value === contractType) return;
    setError(null);
    try {
      await setMember.mutateAsync({
        empresaId,
        businessUnitId,
        sellerUserId,
        active,
        contractType: value,
        reason: `Gestão da franquia definiu a contratação como ${value}`,
        idempotencyKey: crypto.randomUUID(),
      });
    } catch (cause) {
      setError(describeRevendaError(cause));
    }
  }
  return (
    <div className="space-y-1">
      <p className="text-xs uppercase tracking-wide text-muted-foreground">Contratação</p>
      <Select
        value={contractType ?? ""}
        onValueChange={(value) => void change(value)}
        disabled={setMember.isPending}
      >
        <SelectTrigger className="h-9 w-36" aria-label="Tipo de contratação do vendedor">
          <SelectValue placeholder="Definir" />
        </SelectTrigger>
        <SelectContent>
          <SelectItem value="MEI">MEI</SelectItem>
          <SelectItem value="CLT">CLT</SelectItem>
          {/* Indicador PJ vem do cadastro completo (Trem 47); aqui só aparece. */}
          {(contractType as string | null) === "PJ" ? (
            <SelectItem value="PJ" disabled>
              PJ (indicador)
            </SelectItem>
          ) : null}
        </SelectContent>
      </Select>
      {error ? (
        <p role="alert" className="text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}

function GoalControl({
  empresaId,
  businessUnitId,
  sellerUserId,
  periodMonth,
  goalCents,
}: {
  empresaId: string | null;
  businessUnitId: string;
  sellerUserId: string;
  periodMonth: string;
  goalCents: number | null;
}) {
  const setGoal = useSetRevendaSellerGoal();
  const [value, setValue] = useState(goalCents == null ? "" : formatCentsForInput(goalCents));
  const [error, setError] = useState<string | null>(null);
  const key = useRef<{ cents: number; key: string } | null>(null);
  async function save() {
    if (!empresaId) return;
    const cents = parseMoneyToCents(value);
    if (cents == null) return setError("Valor inválido. Exemplo: 5.000,00");
    setError(null);
    if (key.current?.cents !== cents) key.current = { cents, key: crypto.randomUUID() };
    try {
      await setGoal.mutateAsync({
        empresaId,
        businessUnitId,
        sellerUserId,
        periodMonth,
        targetCents: cents,
        reason: `Gestão da franquia definiu a meta de ${formatPeriodMonth(periodMonth)}`,
        idempotencyKey: key.current.key,
      });
      key.current = null;
    } catch (cause) {
      setError(describeRevendaError(cause));
    }
  }
  return (
    <div className="space-y-1">
      <p className="text-xs uppercase tracking-wide text-muted-foreground">
        Meta de {formatPeriodMonth(periodMonth)} (R$)
      </p>
      <div className="flex items-center gap-2">
        <Input
          className="h-9 w-32"
          inputMode="decimal"
          value={value}
          onChange={(event) => setValue(event.target.value)}
          aria-label="Meta do mês em reais"
          placeholder="5.000,00"
        />
        <Button
          variant="outline"
          size="sm"
          disabled={setGoal.isPending}
          onClick={() => void save()}
        >
          Salvar meta
        </Button>
      </div>
      {goalCents == null ? (
        <p className="text-xs text-warning">Sem meta: a comissão CLT fica zerada.</p>
      ) : null}
      {error ? (
        <p role="alert" className="text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}

function TeamMemberToggle({
  empresaId,
  businessUnitId,
  sellerUserId,
  sellerName,
  active,
}: {
  empresaId: string | null;
  businessUnitId: string;
  sellerUserId: string;
  sellerName: string;
  active: boolean;
}) {
  const setMember = useSetRevendaTeamMember();
  const key = useRef<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  async function toggle() {
    if (!empresaId) return;
    if (active && !window.confirm(`Desativar ${sellerName} na equipe desta franquia?`)) return;
    setError(null);
    key.current ??= crypto.randomUUID();
    try {
      await setMember.mutateAsync({
        empresaId,
        businessUnitId,
        sellerUserId,
        active: !active,
        contractType: null,
        reason: active
          ? "Gestão da franquia desativou o vendedor"
          : "Gestão da franquia reativou o vendedor",
        idempotencyKey: key.current,
      });
      key.current = null;
    } catch (cause) {
      setError(describeRevendaError(cause));
    }
  }
  return (
    <div className="flex flex-col items-end gap-1">
      <Button
        variant="outline"
        size="sm"
        disabled={setMember.isPending}
        onClick={() => void toggle()}
      >
        {active ? "Desativar" : "Reativar"}
      </Button>
      {error ? (
        <p role="alert" className="max-w-48 text-right text-xs text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}
