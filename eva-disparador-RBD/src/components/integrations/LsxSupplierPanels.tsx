import { useState, type FormEvent, type ReactNode } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { ArrowRight } from "lucide-react";
import { Link } from "react-router-dom";
import { StatusBadge } from "@/components/eva";
import { LsxNewTierForm } from "@/components/eva/LsxNewTierForm";
import { LsxReferenceEditor, LsxReferenceList } from "@/components/eva/LsxReferenceEditor";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { formatDateTime, validateReason } from "@/lib/eva/ads-integrations";
import {
  failureSourceLabel,
  failureText,
  invoiceDueLabel,
  invoiceMonthLabel,
  livesStatusLabel,
  LSX_CONTRACT_COST_PER_LIFE_CENTS,
  LSX_CONTRACT_MINIMUM_LIVES,
  LSX_INVOICE_DUE_DAY,
  ROUTINE_INFO,
  routineState,
  setLsxRoutineFlag,
  payableStatusLabel,
  refreshLsxInvoicePayables,
  setupLsxMinimumInvoice,
  SPECIALTIES_ROUTINE,
  type LsxRoutine,
  type LsxSupplierStatus,
} from "@/lib/eva/lsx-supplier";
import { parseMoneyToCents } from "@/lib/eva/revenda-share-view";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { Line } from "./IntegrationSettingsPanels";
import { lsxSupplierQueryKey, type LsxSupplierQuery } from "./use-lsx-supplier";

function Unavailable({ query }: { query: LsxSupplierQuery }) {
  if (query.isLoading)
    return (
      <p className="text-sm text-muted-foreground" role="status">
        Carregando…
      </p>
    );
  return (
    <div className="space-y-2">
      <p role="alert" className="text-sm text-destructive">
        {query.error instanceof Error
          ? query.error.message
          : "Não foi possível ler os dados da LSX agora."}
      </p>
      <Button variant="outline" className="min-h-11" onClick={() => void query.refetch()}>
        Tentar de novo
      </Button>
    </div>
  );
}

// ---------------------------------------------------------------- Conexão

/** Linhas extras do bloco Conexão: última sincronização e erros recentes. */
export function LsxConnectionLines({ query }: { query: LsxSupplierQuery }) {
  const status = query.data;
  if (!status)
    return (
      <>
        <Line
          label="Última sincronização"
          value={query.isLoading ? "Carregando…" : "Indisponível"}
        />
        <Line label="Erros recentes" value={query.isLoading ? "Carregando…" : "Indisponível"} />
      </>
    );
  const recent = status.failures.length;
  return (
    <>
      <Line
        label="Última sincronização"
        value={formatDateTime(status.lastSyncAt, "Nenhuma ainda")}
      />
      <Line
        label="Erros recentes"
        value={recent === 0 ? "Nenhum" : `${recent} (veja em Últimas falhas)`}
      />
    </>
  );
}

// ---------------------------------------------------------------- Fatura mínima

/** Primeiro dia do mês anterior (AAAA-MM-01): a fatura que vence agora cobra esse mês. */
function previousMonthStart(today = new Date()): string {
  const d = new Date(Date.UTC(today.getFullYear(), today.getMonth() - 1, 1));
  return d.toISOString().slice(0, 10);
}

const CONTRACT_MINIMUM_CENTS = LSX_CONTRACT_MINIMUM_LIVES * LSX_CONTRACT_COST_PER_LIFE_CENTS;

export function LsxInvoiceSection({
  empresaId,
  status,
}: {
  empresaId: string;
  status: LsxSupplierStatus;
}) {
  const invoice = status.cost.invoice;
  return (
    <div className="space-y-3" data-testid="lsx-invoice">
      <h3 className="text-sm font-semibold">Fatura da LSX</h3>
      {invoice ? (
        <div>
          <Line label="Mês de uso" value={invoiceMonthLabel(invoice.competenceMonth)} />
          <Line label="Vencimento" value={invoiceDueLabel(invoice.dueDate)} />
          <Line label="Contas a pagar" value={payableStatusLabel(invoice.payableStatus)} />
          <Line
            label="Valor da fatura"
            value={
              invoice.amountCents === null
                ? "Aprove uma referência para calcular"
                : formatMoneyCents(invoice.amountCents)
            }
          />
          <Line
            label="Mínimo do contrato"
            value={invoice.minimumCents === null ? "—" : formatMoneyCents(invoice.minimumCents)}
          />
          <Line
            label="Vidas × valor por vida"
            value={invoice.variableCents === null ? "—" : formatMoneyCents(invoice.variableCents)}
          />
          <p className="pt-2 text-sm leading-6 text-muted-foreground">
            {invoice.minimumApplied
              ? "Abaixo do mínimo: a fatura fica no valor mínimo do contrato."
              : "Acima do mínimo: a fatura é o valor real das vidas."}{" "}
            Vence todo dia {invoice.dueDay} e cobra o mês anterior.
            {invoice.posted ? " Já lançada no razão." : " Valor com as vidas de hoje."}
          </p>
        </div>
      ) : (
        <p className="text-sm text-muted-foreground">
          O mínimo mensal da LSX ainda não foi cadastrado.
        </p>
      )}
      {status.diretoria && invoice ? <LsxPayablesRefresh empresaId={empresaId} /> : null}
      {status.diretoria && !invoice ? <LsxMinimumInvoiceForm empresaId={empresaId} /> : null}
    </div>
  );
}

/** Recalcula as 12 próximas faturas em contas a pagar com as vidas de hoje (só as pendentes). */
export function LsxPayablesRefresh({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const mutation = useMutation({
    mutationFn: () => refreshLsxInvoicePayables(empresaId),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: lsxSupplierQueryKey(empresaId) });
    },
  });
  return (
    <div className="space-y-2">
      <Button
        variant="outline"
        className="min-h-11"
        disabled={mutation.isPending}
        onClick={() => mutation.mutate()}
      >
        {mutation.isPending ? "Atualizando…" : "Atualizar contas a pagar da LSX"}
      </Button>
      {mutation.isError ? (
        <p role="alert" className="text-sm text-destructive">
          {mutation.error instanceof Error
            ? mutation.error.message
            : "Não foi possível atualizar agora."}
        </p>
      ) : null}
      {mutation.isSuccess ? (
        <p role="status" className="text-sm text-muted-foreground">
          Contas a pagar da LSX atualizadas.
        </p>
      ) : null}
    </div>
  );
}

export function LsxMinimumInvoiceForm({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const [amount, setAmount] = useState(formatCentsInput(CONTRACT_MINIMUM_CENTS));
  const [from, setFrom] = useState(previousMonthStart());
  const [reason, setReason] = useState(
    `Contrato LSX: mínimo de ${LSX_CONTRACT_MINIMUM_LIVES} vidas × ${formatMoneyCents(
      LSX_CONTRACT_COST_PER_LIFE_CENTS,
    )} por vida`,
  );
  const [error, setError] = useState<string | null>(null);
  const mutation = useMutation({
    mutationFn: (cents: number) =>
      setupLsxMinimumInvoice({
        empresaId,
        monthlyMinimumCents: cents,
        effectiveFrom: from,
        dueDay: LSX_INVOICE_DUE_DAY,
        reason,
      }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: lsxSupplierQueryKey(empresaId) });
    },
    onError: (cause) =>
      setError(cause instanceof Error ? cause.message : "Não foi possível cadastrar agora."),
  });

  function submit(event: FormEvent) {
    event.preventDefault();
    setError(null);
    const cents = parseMoneyToCents(amount);
    if (cents === null || cents <= 0) return setError("Informe o valor mínimo, como 3.450,00.");
    if (!from) return setError("Informe a partir de qual mês vale.");
    if (reason.trim().length < 5) return setError("Conte o motivo.");
    mutation.mutate(cents);
  }

  return (
    <form className="space-y-3" onSubmit={submit} data-testid="lsx-minimum-form">
      <p className="text-sm leading-6 text-muted-foreground">
        Contrato: {LSX_CONTRACT_MINIMUM_LIVES} vidas ×{" "}
        {formatMoneyCents(LSX_CONTRACT_COST_PER_LIFE_CENTS)} ={" "}
        {formatMoneyCents(CONTRACT_MINIMUM_CENTS)} por mês, vencendo todo dia {LSX_INVOICE_DUE_DAY}.
      </p>
      <div className="grid gap-3 sm:grid-cols-2">
        <div className="space-y-1.5">
          <Label htmlFor="lsx-minimum">Mínimo mensal (R$)</Label>
          <Input
            id="lsx-minimum"
            inputMode="decimal"
            value={amount}
            onChange={(event) => setAmount(event.target.value)}
          />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="lsx-minimum-from">Vale a partir de</Label>
          <Input
            id="lsx-minimum-from"
            type="date"
            value={from}
            onChange={(event) => setFrom(event.target.value)}
          />
        </div>
      </div>
      <div className="space-y-1.5">
        <Label htmlFor="lsx-minimum-reason">Motivo</Label>
        <Textarea
          id="lsx-minimum-reason"
          value={reason}
          onChange={(event) => setReason(event.target.value)}
        />
      </div>
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
      <Button type="submit" className="min-h-11" disabled={mutation.isPending}>
        {mutation.isPending ? "Cadastrando…" : "Cadastrar fatura mínima"}
      </Button>
    </form>
  );
}

function formatCentsInput(cents: number): string {
  return (cents / 100).toLocaleString("pt-BR", { minimumFractionDigits: 2 });
}

// ---------------------------------------------------------------- Custo

export function LsxCostPanel({ empresaId, query }: { empresaId: string; query: LsxSupplierQuery }) {
  const status = query.data;
  return (
    <div className="space-y-4" data-testid="lsx-cost">
      {status ? (
        <div>
          <Line
            label="Custo por vida na faixa atual"
            value={
              status.cost.tier
                ? formatMoneyCents(status.cost.tier.costPerLifeCents)
                : "Sem referência aprovada"
            }
          />
          <Line
            label="Vidas cobertas pelos planos ativos"
            value={String(status.cost.coveredLives)}
          />
          <Line
            label="Custo mensal estimado"
            value={
              status.cost.estimatedMonthlyCents === null
                ? "Aprove uma referência para estimar"
                : formatMoneyCents(status.cost.estimatedMonthlyCents)
            }
          />
        </div>
      ) : (
        <Unavailable query={query} />
      )}
      <p className="text-sm leading-6 text-muted-foreground">
        A estimativa é vidas × custo por vida da faixa; a fatura real da LSX a substitui. O mínimo
        mensal da LSX é custo da MobiMedical e não sai dos 30% da franquia.
      </p>
      {status ? <LsxInvoiceSection empresaId={empresaId} status={status} /> : null}
      <div className="space-y-3">
        <h3 className="text-sm font-semibold">Referência por vida (faixas)</h3>
        {status?.diretoria ? (
          <>
            <LsxReferenceEditor empresaId={empresaId} embedded />
            <LsxNewTierForm empresaId={empresaId} embedded />
          </>
        ) : (
          <>
            <LsxReferenceList empresaId={empresaId} />
            {status ? (
              <p className="text-xs text-muted-foreground">Só a Diretoria altera as faixas.</p>
            ) : null}
          </>
        )}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- Vidas

const FINANCE_PATH = "/financeiro";
const CLIENTS_PATH = "/crm/clientes";

export function LsxLivesPanel({ query }: { query: LsxSupplierQuery }) {
  const status = query.data;
  if (!status) return <Unavailable query={query} />;
  const { lives, reconciliation } = status;
  const rows = Object.entries(lives.byStatus).sort(([a], [b]) => a.localeCompare(b));
  const lsxDivergences = reconciliation?.lsxDivergences ?? 0;
  return (
    <div className="space-y-4" data-testid="lsx-lives">
      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <Metric label="Com acesso na Eva" value={lives.evaActive} />
        <Metric label="Ativas na LSX" value={lives.lsxActive} />
        <Metric label="Inativas na LSX" value={lives.lsxInactive} />
        <Metric
          label="Diferentes entre os dois"
          value={lives.divergent}
          warn={lives.divergent > 0}
        />
      </div>
      {rows.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          Nenhum paciente ligado à LSX ainda. Quando alguém contratar ou for importado, ele aparece
          aqui.
        </p>
      ) : (
        <ul className="divide-y divide-border/60 text-sm" data-testid="lsx-lives-rows">
          {rows.map(([key, row]) => (
            <li
              key={key}
              className="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1 py-2.5"
            >
              <span className="font-medium">{livesStatusLabel(key)}</span>
              <span className="text-muted-foreground">
                {row.eva} na Eva · {row.lsxActive} ativa{row.lsxActive === 1 ? "" : "s"} na LSX ·{" "}
                {row.lsxInactive} inativa{row.lsxInactive === 1 ? "" : "s"}
                {row.lsxUnknown > 0 ? ` · ${row.lsxUnknown} sem confirmação` : ""}
              </span>
            </li>
          ))}
        </ul>
      )}
      {lives.truncated ? (
        <p className="text-xs text-muted-foreground">
          Mostrando os primeiros 5 mil pacientes ligados à LSX.
        </p>
      ) : null}
      <div className="rounded-2xl border border-border/60 p-3 text-sm">
        {reconciliation ? (
          <p>
            Conciliação de {reconciliation.reportDate.split("-").reverse().join("/")}:{" "}
            <strong>
              {lsxDivergences === 0
                ? "nenhuma diferença com a LSX"
                : `${lsxDivergences} diferença${lsxDivergences === 1 ? "" : "s"} com a LSX`}
            </strong>
            .
          </p>
        ) : (
          <p className="text-muted-foreground">
            Ainda não há conciliação diária. Ligue a rotina “Conciliação diária” abaixo para
            comparar contratos, pagamentos e LSX todo dia.
          </p>
        )}
        <div className="mt-2 flex flex-wrap gap-x-4 gap-y-1">
          <Link
            to={FINANCE_PATH}
            className="inline-flex min-h-11 items-center gap-1 font-medium text-primary hover:underline"
          >
            Ver a conciliação no Financeiro
            <ArrowRight className="h-4 w-4" aria-hidden="true" />
          </Link>
          <Link
            to={CLIENTS_PATH}
            className="inline-flex min-h-11 items-center gap-1 font-medium text-primary hover:underline"
          >
            Abrir os clientes
            <ArrowRight className="h-4 w-4" aria-hidden="true" />
          </Link>
        </div>
      </div>
    </div>
  );
}

function Metric({ label, value, warn }: { label: string; value: number; warn?: boolean }) {
  return (
    <div className="rounded-2xl border border-border/60 p-3">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className={`mt-1 text-2xl font-semibold ${warn ? "text-warning" : ""}`}>{value}</p>
    </div>
  );
}

// ---------------------------------------------------------------- Rotinas

function RoutineRow({
  routine,
  status,
  onToggle,
}: {
  routine: LsxRoutine;
  status: LsxSupplierStatus;
  onToggle: (routine: LsxRoutine, enable: boolean) => void;
}) {
  const info = ROUTINE_INFO[routine.key];
  const state = routineState(routine);
  const isImport = routine.key === "patient_import";
  const lastImport = status.lastImport;
  return (
    <li className="space-y-2 py-4 first:pt-0" data-testid={`lsx-routine-${routine.key}`}>
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="text-sm font-semibold">{info.title}</h3>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">{info.description}</p>
        </div>
        {status.diretoria ? (
          <Switch
            className="mt-0.5 shrink-0"
            checked={routine.enabled}
            aria-label={`${info.title}: ${routine.enabled ? "ligada" : "desligada"}`}
            onCheckedChange={(next) => onToggle(routine, next)}
          />
        ) : null}
      </div>
      <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm">
        <StatusBadge tone={state.tone}>{state.label}</StatusBadge>
        <span className="text-muted-foreground">
          Última execução: {formatDateTime(routine.lastRunAt, "nenhuma ainda")}
        </span>
        {routine.pending > 0 ? (
          <span className="text-muted-foreground">{routine.pending} na fila</span>
        ) : null}
        {routine.openFailures > 0 ? (
          <span className="text-destructive">
            {routine.openFailures} falha{routine.openFailures === 1 ? "" : "s"} em aberto
          </span>
        ) : null}
      </div>
      {isImport && lastImport ? (
        <p className="text-xs text-muted-foreground">
          Última leitura ({lastImport.mode === "APPLY" ? "gravando" : "simulação"}):{" "}
          {lastImport.providerCount === null
            ? "sem contagem"
            : `${lastImport.providerCount} paciente(s) na LSX`}
          {lastImport.missingCount ? `, ${lastImport.missingCount} ainda fora da Eva` : ""}.
        </p>
      ) : null}
    </li>
  );
}

export function LsxRoutinesPanel({
  empresaId,
  query,
}: {
  empresaId: string;
  query: LsxSupplierQuery;
}) {
  const queryClient = useQueryClient();
  const [target, setTarget] = useState<{ routine: LsxRoutine; enable: boolean } | null>(null);
  const [reason, setReason] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const mutation = useMutation({
    mutationFn: (input: { routine: LsxRoutine; enable: boolean }) =>
      setLsxRoutineFlag({
        empresaId,
        flagKey: input.routine.flagKey,
        enabled: input.enable,
        reason,
      }),
    onSuccess: async () => {
      close();
      await queryClient.invalidateQueries({ queryKey: lsxSupplierQueryKey(empresaId) });
    },
    onError: (error) =>
      setFormError(error instanceof Error ? error.message : "Não foi possível concluir agora."),
  });

  function close() {
    setTarget(null);
    setReason("");
    setFormError(null);
  }

  const status = query.data;
  if (!status) return <Unavailable query={query} />;

  return (
    <div className="space-y-4" data-testid="lsx-routines">
      <ul className="divide-y divide-border/60">
        {status.routines.map((routine) => (
          <RoutineRow
            key={routine.key}
            routine={routine}
            status={status}
            onToggle={(r, enable) => {
              setFormError(null);
              setTarget({ routine: r, enable });
            }}
          />
        ))}
        <li className="space-y-2 py-4 last:pb-0" data-testid="lsx-routine-specialties">
          <h3 className="text-sm font-semibold">{SPECIALTIES_ROUTINE.title}</h3>
          <p className="text-sm leading-6 text-muted-foreground">
            {SPECIALTIES_ROUTINE.description}
          </p>
          <StatusBadge tone="success">Sempre ligada</StatusBadge>
        </li>
      </ul>
      {status.diretoria ? null : (
        <p className="text-xs text-muted-foreground">Só a Diretoria liga e desliga as rotinas.</p>
      )}
      <Button asChild variant="outline" className="min-h-11">
        <Link to="/clinica">Abrir a clínica</Link>
      </Button>

      <Dialog open={target !== null} onOpenChange={(open) => (open ? null : close())}>
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <DialogHeader>
            <DialogTitle>{target?.enable ? "Ligar a rotina" : "Desligar a rotina"}</DialogTitle>
            <DialogDescription>
              {target ? ROUTINE_INFO[target.routine.key].title : ""}.{" "}
              {target?.enable
                ? "A Eva passa a executar esta rotina."
                : "A Eva para de executar esta rotina; nada é apagado."}
            </DialogDescription>
          </DialogHeader>
          <form
            className="grid gap-4"
            onSubmit={(event) => {
              event.preventDefault();
              const problem = validateReason(reason);
              if (problem) return setFormError(problem);
              if (target) mutation.mutate(target);
            }}
          >
            <div className="grid gap-2">
              <Label htmlFor="lsx-flag-reason">Motivo (fica registrado)</Label>
              <Textarea
                id="lsx-flag-reason"
                value={reason}
                rows={2}
                maxLength={300}
                onChange={(event) => setReason(event.target.value)}
              />
            </div>
            {formError ? (
              <p role="alert" className="text-sm text-destructive">
                {formError}
              </p>
            ) : null}
            <DialogFooter className="gap-2">
              <Button type="button" variant="outline" className="min-h-11" onClick={close}>
                Cancelar
              </Button>
              <Button
                type="submit"
                className="min-h-11"
                variant={target?.enable ? "default" : "destructive"}
                disabled={mutation.isPending}
              >
                {target?.enable ? "Ligar" : "Desligar"}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </div>
  );
}

// ---------------------------------------------------------------- Falhas

export function LsxFailuresPanel({ query }: { query: LsxSupplierQuery }): ReactNode {
  const status = query.data;
  if (!status) return <Unavailable query={query} />;
  if (status.failures.length === 0)
    return <p className="text-sm text-muted-foreground">Nenhuma falha recente com a LSX.</p>;
  return (
    <ul className="divide-y divide-border/60 text-sm" data-testid="lsx-failures">
      {status.failures.map((failure, index) => (
        <li
          key={`${failure.source}-${failure.at}-${index}`}
          className="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1 py-2.5"
        >
          <span>
            <span className="font-medium">{failureSourceLabel(failure.source)}</span>
            {" · "}
            {failureText(failure.code)}
          </span>
          <span className="text-muted-foreground">{formatDateTime(failure.at, "sem data")}</span>
        </li>
      ))}
    </ul>
  );
}
