import { CheckCircle2 } from "lucide-react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useMemo, useState } from "react";
import { DataTable } from "../components/DataTable";
import { Badge, Button, Card, EmptyState, Skeleton } from "../components/ui";
import { QueryError, QueryLoading } from "../components/QueryState";
import { useCommissions } from "../data/platform-data";
import { generalStatusLabel } from "../lib/status-labels";
import { StatusBadge } from "../components/StatusBadge";
import { env } from "../lib/env";
import { useTenantRuntime } from "../config/TenantRuntime";
import {
  approveCommissionBatch,
  batchStatusLabel,
  cancelCommissionBatch,
  chargeLabel,
  commissionQueryKeys,
  commissionStatusLabel,
  createCommissionBatch,
  defaultPeriod,
  eligibilityText,
  emptyRuleForm,
  fetchCommissionBatches,
  fetchCommissionContext,
  fetchCommissionEntries,
  fetchSellerReport,
  formatCents,
  formatDate,
  lineSummary,
  markCommissionBatchPaid,
  missingFieldLabel,
  newBatchKey,
  paidAtInput,
  productLabel,
  retireCommissionRule,
  reversalText,
  roleLabel,
  saveCommissionRule,
  scopeDescription,
  validatePeriod,
  validateRuleForm,
  type CommissionBase,
  type CommissionBatchRow,
  type CommissionContext,
  type CommissionLineForm,
  type CommissionLineType,
  type CommissionProductCode,
  type CommissionProductRule,
  type CommissionRuleErrors,
  type CommissionRuleForm,
  type SellerReportFilter,
} from "../lib/commission-data";

export function CommissionsPage() {
  // A demonstração continua igual; com o banco conectado a tela é real.
  if (env.useMocks) return <DemoCommissionsPage />;
  return <ConnectedCommissionsPage />;
}

function DemoCommissionsPage() {
  const query = useCommissions();
  return (
    <Card
      title="Comissões"
      description="Comissão é independente do split institucional e possui reversão."
      action={
        <Button>
          <CheckCircle2 size={16} /> Criar lote
        </Button>
      }
    >
      {query.isLoading && <Skeleton className="table-skeleton" />}
      {query.error && (
        <EmptyState title="Falha ao carregar comissões" description={query.error.message} />
      )}
      {!query.isLoading && !query.error && (
        <DataTable
          rows={query.data ?? []}
          getKey={(entry) => entry.id}
          columns={[
            { key: "seller", header: "Vendedor", render: (entry) => entry.seller },
            { key: "product", header: "Produto", render: (entry) => entry.product },
            { key: "sale", header: "Venda", render: (entry) => entry.sale },
            { key: "amount", header: "Valor", render: (entry) => entry.amount },
            {
              key: "status",
              header: "Status",
              render: (entry) => <StatusBadge status={generalStatusLabel(entry.status)} />,
            },
          ]}
        />
      )}
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Modo conectado
// ---------------------------------------------------------------------------

function ConnectedCommissionsPage() {
  const { tenant } = useTenantRuntime();
  const context = useQuery({
    queryKey: commissionQueryKeys.context(tenant.slug),
    queryFn: () => fetchCommissionContext(tenant.slug),
  });

  if (context.isLoading) return <QueryLoading label="Conferindo o seu acesso às comissões…" />;
  if (context.error) return <QueryError error={context.error} />;
  const data = context.data;
  if (!data?.planTenant) {
    return (
      <Card title="Comissões">
        <EmptyState
          title="Comissão de planos não disponível"
          description="Esta empresa não usa a comissão de planos."
        />
      </Card>
    );
  }
  if (data.scope === "NONE") {
    return (
      <Card title="Comissões">
        <EmptyState title="Sem acesso às comissões" description={scopeDescription("NONE")} />
      </Card>
    );
  }
  return <CommissionsWorkspace tenantSlug={tenant.slug} context={data} />;
}

function CommissionsWorkspace({
  tenantSlug,
  context,
}: {
  tenantSlug: string;
  context: CommissionContext;
}) {
  const queryClient = useQueryClient();
  const entries = useQuery({
    queryKey: commissionQueryKeys.entries(tenantSlug),
    queryFn: fetchCommissionEntries,
  });
  const batches = useQuery({
    queryKey: commissionQueryKeys.batches(tenantSlug),
    queryFn: fetchCommissionBatches,
    enabled: context.canManage,
  });
  const [statusFilter, setStatusFilter] = useState("TODAS");

  const refresh = async () => {
    await Promise.all([
      queryClient.invalidateQueries({ queryKey: commissionQueryKeys.context(tenantSlug) }),
      queryClient.invalidateQueries({ queryKey: commissionQueryKeys.entries(tenantSlug) }),
      queryClient.invalidateQueries({ queryKey: commissionQueryKeys.batches(tenantSlug) }),
      queryClient.invalidateQueries({ queryKey: ["commission-report", tenantSlug] }),
    ]);
  };

  const rows = useMemo(() => entries.data ?? [], [entries.data]);
  const totals = useMemo(() => {
    const sum = (statuses: string[]) =>
      rows
        .filter((row) => statuses.includes(row.status))
        .reduce((acc, row) => acc + row.amountCents, 0n);
    return {
      awaiting: sum(["ESTIMATED", "AWAITING_ELIGIBILITY"]),
      eligible: sum(["ELIGIBLE"]),
      approved: sum(["APPROVED"]),
      paid: sum(["PAID"]),
    };
  }, [rows]);
  const filtered =
    statusFilter === "TODAS" ? rows : rows.filter((row) => row.status === statusFilter);

  return (
    <div className="page-stack">
      <Card
        title="Comissões"
        description={`${scopeDescription(context.scope)} Os valores da regra ainda dependem da resposta do cliente.`}
      >
        <section className="metric-grid metric-grid-four" aria-label="Resumo das comissões">
          <article className="metric-card">
            <span>Aguardando prazo</span>
            <strong>{formatCents(totals.awaiting)}</strong>
            <small>Cliente pagou, ainda no prazo da regra</small>
          </article>
          <article className="metric-card">
            <span>A pagar</span>
            <strong>{formatCents(totals.eligible)}</strong>
            <small>Entram no próximo lote</small>
          </article>
          <article className="metric-card">
            <span>Aprovadas</span>
            <strong>{formatCents(totals.approved)}</strong>
            <small>Em lote aprovado</small>
          </article>
          <article className="metric-card">
            <span>Pagas</span>
            <strong>{formatCents(totals.paid)}</strong>
            <small>Pagas fora do sistema</small>
          </article>
        </section>
      </Card>

      <RulesCard tenantSlug={tenantSlug} context={context} onChanged={refresh} />

      <Card
        title="Lançamentos"
        description="Uma linha por pagamento do cliente, para o vendedor e para o supervisor."
      >
        <div className="toolbar" aria-label="Filtros das comissões">
          <select
            value={statusFilter}
            onChange={(event) => setStatusFilter(event.target.value)}
            aria-label="Filtrar por situação"
          >
            <option value="TODAS">Todas as situações</option>
            <option value="AWAITING_ELIGIBILITY">Aguardando prazo</option>
            <option value="ELIGIBLE">A pagar</option>
            <option value="APPROVED">Aprovadas</option>
            <option value="PAID">Pagas</option>
            <option value="REVERSED">Estornadas</option>
          </select>
        </div>
        {entries.isLoading && <QueryLoading label="Carregando comissões…" />}
        {entries.error && <QueryError error={entries.error} />}
        {!entries.isLoading && !entries.error && filtered.length === 0 && (
          <EmptyState
            title="Nenhuma comissão encontrada"
            description="As comissões aparecem aqui quando o cliente paga e há regra cadastrada."
          />
        )}
        {!entries.isLoading && !entries.error && filtered.length > 0 && (
          <DataTable
            rows={filtered}
            getKey={(row) => row.id}
            columns={[
              {
                key: "seller",
                header: "Quem recebe",
                render: (row) => (
                  <div>
                    <strong>{row.sellerName}</strong>
                    <div className="muted">{roleLabel(row)}</div>
                  </div>
                ),
              },
              {
                key: "sale",
                header: "Venda",
                render: (row) => (
                  <div>
                    <strong>{row.orderNumber}</strong>
                    <div className="muted">
                      {row.customerName} · {productLabel(row.productCode)}
                    </div>
                  </div>
                ),
              },
              {
                key: "charge",
                header: "Pagamento",
                render: (row) =>
                  row.isClawback ? `Desconto · ${chargeLabel(row)}` : chargeLabel(row),
              },
              { key: "amount", header: "Valor", render: (row) => formatCents(row.amountCents) },
              {
                key: "eligible",
                header: "A pagar em",
                render: (row) => formatDate(row.eligibleAt),
              },
              {
                key: "status",
                header: "Situação",
                render: (row) => {
                  const label = commissionStatusLabel(row.status);
                  return (
                    <div>
                      <Badge tone={label.tone}>{label.label}</Badge>
                      {row.reversedAt && row.status !== "REVERSED" && (
                        <div className="muted">Estornada depois (desconto no próximo lote)</div>
                      )}
                    </div>
                  );
                },
              },
              {
                key: "batch",
                header: "Lote",
                render: (row) =>
                  row.batchNumber
                    ? `${row.batchNumber} · ${batchStatusLabel(row.batchStatus).label}`
                    : "—",
              },
            ]}
          />
        )}
      </Card>

      {context.canManage && (
        <BatchesCard
          tenantSlug={tenantSlug}
          today={context.today}
          batches={batches.data ?? []}
          loading={batches.isLoading}
          error={batches.error}
          onChanged={refresh}
        />
      )}

      <SellerReportCard tenantSlug={tenantSlug} context={context} batches={batches.data ?? []} />
    </div>
  );
}

// ---------------------------------------------------------------------------
// Regra
// ---------------------------------------------------------------------------

function RulesCard({
  tenantSlug,
  context,
  onChanged,
}: {
  tenantSlug: string;
  context: CommissionContext;
  onChanged: () => Promise<void>;
}) {
  const [editing, setEditing] = useState<CommissionProductCode | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const retire = async (productCode: CommissionProductCode) => {
    setBusy(true);
    setError(null);
    setNotice(null);
    try {
      await retireCommissionRule(tenantSlug, productCode);
      setNotice(
        `Regra de ${productLabel(productCode).toLowerCase()} encerrada. As comissões já geradas continuam.`,
      );
      await onChanged();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Não foi possível encerrar a regra.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <Card
      title="Regra de comissão"
      description="Sem regra cadastrada nenhuma comissão nova é gerada. A regra vale para os pagamentos feitos a partir da data informada."
    >
      {context.products.map((product) => (
        <ProductRuleSummary
          key={product.productCode}
          product={product}
          canManage={context.canManage}
          busy={busy}
          onEdit={() => {
            setEditing(product.productCode);
            setNotice(null);
            setError(null);
          }}
          onRetire={() => void retire(product.productCode)}
        />
      ))}
      {notice && (
        <p className="form-status" role="status">
          {notice}
        </p>
      )}
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      {editing && context.canManage && (
        <RuleForm
          key={editing}
          tenantSlug={tenantSlug}
          productCode={editing}
          today={context.today}
          onCancel={() => setEditing(null)}
          onSaved={async () => {
            setEditing(null);
            setNotice("Regra salva. Vale para os pagamentos a partir da data informada.");
            await onChanged();
          }}
        />
      )}
    </Card>
  );
}

function ProductRuleSummary({
  product,
  canManage,
  busy,
  onEdit,
  onRetire,
}: {
  product: CommissionProductRule;
  canManage: boolean;
  busy: boolean;
  onEdit: () => void;
  onRetire: () => void;
}) {
  const config = product.config;
  return (
    <section className="rule-summary" aria-label={`Regra de ${productLabel(product.productCode)}`}>
      <h3>
        {productLabel(product.productCode)}{" "}
        {config ? (
          <Badge tone="success">
            {config.source === "COMMISSION_RULE"
              ? `Regra cadastrada (versão ${config.version ?? 1})`
              : "Pelo planRules"}
          </Badge>
        ) : (
          <Badge tone="warning">Sem regra</Badge>
        )}
      </h3>
      {config ? (
        <ul>
          <li>Vendedor: {lineSummary(config.seller)}.</li>
          <li>
            {config.supervisor
              ? `Supervisor: ${lineSummary(config.supervisor)}.`
              : "Supervisor: sem comissão sobre a venda da equipe."}
          </li>
          <li>{eligibilityText(config.eligibilityDays)}</li>
          <li>{reversalText(config)}</li>
          {config.effectiveFrom && <li>Vale desde {formatDate(config.effectiveFrom)}.</li>}
        </ul>
      ) : (
        <div className="muted">
          <p>Nenhuma comissão nova é gerada para este produto.</p>
          {product.legacyFirstPaymentRule && (
            <p>Continua valendo a comissão do 1º pagamento que já existia.</p>
          )}
          {product.missing.length > 0 && (
            <p>Pendente com o cliente: {product.missing.map(missingFieldLabel).join(", ")}.</p>
          )}
        </div>
      )}
      {canManage && (
        <div className="card-actions">
          <Button variant="secondary" onClick={onEdit} disabled={busy}>
            {config ? "Nova versão da regra" : "Cadastrar regra"}
          </Button>
          {config?.source === "COMMISSION_RULE" && (
            <Button variant="secondary" onClick={onRetire} disabled={busy}>
              Encerrar regra
            </Button>
          )}
        </div>
      )}
    </section>
  );
}

function LineFields({
  prefix,
  line,
  errors,
  onChange,
}: {
  prefix: "seller" | "supervisor";
  line: CommissionLineForm;
  errors: CommissionRuleErrors;
  onChange: (next: CommissionLineForm) => void;
}) {
  const who = prefix === "seller" ? "vendedor" : "supervisor";
  const valueError = errors[`${prefix}Value`];
  const countError = errors[`${prefix}MonthlyCount`];
  return (
    <>
      <label className="field">
        <span className="field-label">Tipo ({who})</span>
        <select
          value={line.type}
          onChange={(event) =>
            onChange({ ...line, type: event.target.value as CommissionLineType, value: "" })
          }
        >
          <option value="PERCENTAGE">Percentual</option>
          <option value="FIXED">Valor fixo</option>
        </select>
      </label>
      <label className="field">
        <span className="field-label">
          {line.type === "PERCENTAGE" ? `Percentual (${who})` : `Valor fixo (${who})`}
        </span>
        <input
          value={line.value}
          onChange={(event) => onChange({ ...line, value: event.target.value })}
          aria-invalid={Boolean(valueError)}
          placeholder={line.type === "PERCENTAGE" ? "Ex.: 10 ou 7,5" : "Ex.: 20,00"}
          inputMode="decimal"
        />
        <span className="field-hint">
          {line.type === "PERCENTAGE"
            ? "Sobre o valor de cada pagamento, sem multa e juros."
            : "Por pagamento que conta."}
        </span>
        {valueError && <span className="field-error">{valueError}</span>}
      </label>
      <label className="field">
        <span className="field-label">Base ({who})</span>
        <select
          value={line.base}
          onChange={(event) => onChange({ ...line, base: event.target.value as CommissionBase })}
        >
          <option value="ADHESION">Adesão</option>
          <option value="MONTHLY">Mensalidade</option>
          <option value="BOTH">Adesão e mensalidade</option>
        </select>
      </label>
      {line.base !== "ADHESION" && (
        <label className="field">
          <span className="field-label">Quantas mensalidades pagam comissão ({who})</span>
          <input
            value={line.monthlyCount}
            onChange={(event) => onChange({ ...line, monthlyCount: event.target.value })}
            aria-invalid={Boolean(countError)}
            inputMode="numeric"
            placeholder="Ex.: 3"
          />
          {countError && <span className="field-error">{countError}</span>}
        </label>
      )}
    </>
  );
}

function RuleForm({
  tenantSlug,
  productCode,
  today,
  onCancel,
  onSaved,
}: {
  tenantSlug: string;
  productCode: CommissionProductCode;
  today: string;
  onCancel: () => void;
  onSaved: () => Promise<void>;
}) {
  const [form, setForm] = useState<CommissionRuleForm>(() => emptyRuleForm(productCode, today));
  const [errors, setErrors] = useState<CommissionRuleErrors>({});
  const [failure, setFailure] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const update = <K extends keyof CommissionRuleForm>(key: K, value: CommissionRuleForm[K]) =>
    setForm((current) => ({ ...current, [key]: value }));

  const submit = async () => {
    const found = validateRuleForm(form);
    setErrors(found);
    setFailure(null);
    if (Object.keys(found).length > 0) return;
    setBusy(true);
    try {
      await saveCommissionRule(tenantSlug, form);
      await onSaved();
    } catch (cause) {
      setFailure(cause instanceof Error ? cause.message : "Não foi possível salvar a regra.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <Card
      title={`Regra de ${productLabel(productCode).toLowerCase()}`}
      description="Use os valores combinados com o cliente. Salvar cria uma versão nova; a anterior fica guardada."
    >
      <div className="form-grid">
        <LineFields
          prefix="seller"
          line={form.seller}
          errors={errors}
          onChange={(next) => update("seller", next)}
        />
        <label className="field">
          <span className="field-label">Fica a pagar depois de quantos dias</span>
          <input
            value={form.eligibilityDays}
            onChange={(event) => update("eligibilityDays", event.target.value)}
            aria-invalid={Boolean(errors.eligibilityDays)}
            inputMode="numeric"
          />
          <span className="field-hint">0 = no dia em que o cliente paga.</span>
          {errors.eligibilityDays && <span className="field-error">{errors.eligibilityDays}</span>}
        </label>
        <label className="field">
          <span className="field-label">Estorna se cancelar em até (dias)</span>
          <input
            value={form.cancelDays}
            onChange={(event) => update("cancelDays", event.target.value)}
            aria-invalid={Boolean(errors.cancelDays)}
            inputMode="numeric"
            placeholder="Vazio = não estorna"
          />
          {errors.cancelDays && <span className="field-error">{errors.cancelDays}</span>}
        </label>
        <label className="field">
          <span className="field-label">Estorna se atrasar em até (dias)</span>
          <input
            value={form.delinquencyDays}
            onChange={(event) => update("delinquencyDays", event.target.value)}
            aria-invalid={Boolean(errors.delinquencyDays)}
            inputMode="numeric"
            placeholder="Vazio = não estorna"
          />
          <span className="field-hint">Conta da ativação do plano até o vencimento em atraso.</span>
          {errors.delinquencyDays && <span className="field-error">{errors.delinquencyDays}</span>}
        </label>
        <label className="field">
          <span className="field-label">Vale a partir de</span>
          <input
            type="date"
            value={form.effectiveFrom}
            onChange={(event) => update("effectiveFrom", event.target.value)}
            aria-invalid={Boolean(errors.effectiveFrom)}
          />
          {errors.effectiveFrom && <span className="field-error">{errors.effectiveFrom}</span>}
        </label>
        <label className="field">
          <span className="field-label">Comissão do supervisor</span>
          <select
            value={form.supervisorEnabled ? "SIM" : "NAO"}
            onChange={(event) => update("supervisorEnabled", event.target.value === "SIM")}
          >
            <option value="NAO">Não</option>
            <option value="SIM">Sim, sobre as vendas da equipe</option>
          </select>
        </label>
        {form.supervisorEnabled && (
          <LineFields
            prefix="supervisor"
            line={form.supervisor}
            errors={errors}
            onChange={(next) => update("supervisor", next)}
          />
        )}
        <label className="field">
          <span className="field-label">Observação (opcional)</span>
          <input
            value={form.notes}
            onChange={(event) => update("notes", event.target.value)}
            aria-invalid={Boolean(errors.notes)}
            placeholder="Ex.: combinado na reunião de outubro"
          />
          {errors.notes && <span className="field-error">{errors.notes}</span>}
        </label>
      </div>
      {failure && (
        <p className="field-error" role="alert">
          {failure}
        </p>
      )}
      <div className="card-actions">
        <Button variant="secondary" onClick={onCancel} disabled={busy}>
          Cancelar
        </Button>
        <Button onClick={() => void submit()} disabled={busy}>
          {busy ? "Salvando…" : "Salvar regra"}
        </Button>
      </div>
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Fechamento
// ---------------------------------------------------------------------------

type BatchPanel = { kind: "pay" | "cancel"; batch: CommissionBatchRow } | null;

function BatchesCard({
  tenantSlug,
  today,
  batches,
  loading,
  error,
  onChanged,
}: {
  tenantSlug: string;
  today: string;
  batches: CommissionBatchRow[];
  loading: boolean;
  error: unknown;
  onChanged: () => Promise<void>;
}) {
  const [period, setPeriod] = useState(() => defaultPeriod(today));
  const [batchKey, setBatchKey] = useState(newBatchKey);
  const [panel, setPanel] = useState<BatchPanel>(null);
  const [paidAt, setPaidAt] = useState(today);
  const [reference, setReference] = useState("");
  const [notes, setNotes] = useState("");
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [failure, setFailure] = useState<string | null>(null);

  const run = async (action: () => Promise<unknown>, success: string) => {
    setBusy(true);
    setFailure(null);
    setNotice(null);
    try {
      await action();
      setNotice(success);
      setPanel(null);
      await onChanged();
    } catch (cause) {
      setFailure(cause instanceof Error ? cause.message : "Não foi possível concluir.");
    } finally {
      setBusy(false);
    }
  };

  const createBatch = () => {
    const problem = validatePeriod(period.periodStart, period.periodEnd, today);
    if (problem) {
      setFailure(problem);
      return;
    }
    void run(async () => {
      await createCommissionBatch(tenantSlug, period, batchKey);
      setBatchKey(newBatchKey());
    }, "Lote criado em rascunho. Confira e aprove.");
  };

  return (
    <Card
      title="Fechamento"
      description="Junte as comissões a pagar do período em um lote, aprove e registre o pagamento feito fora do sistema."
    >
      <div className="form-grid">
        <label className="field">
          <span className="field-label">Início do período</span>
          <input
            type="date"
            value={period.periodStart}
            onChange={(event) =>
              setPeriod((current) => ({ ...current, periodStart: event.target.value }))
            }
          />
        </label>
        <label className="field">
          <span className="field-label">Fim do período</span>
          <input
            type="date"
            value={period.periodEnd}
            onChange={(event) =>
              setPeriod((current) => ({ ...current, periodEnd: event.target.value }))
            }
          />
          <span className="field-hint">
            Entram as comissões que ficaram a pagar nessas datas e ainda estão fora de lote.
          </span>
        </label>
      </div>
      <div className="card-actions">
        <Button onClick={createBatch} disabled={busy}>
          <CheckCircle2 size={16} /> Criar lote
        </Button>
      </div>
      {notice && (
        <p className="form-status" role="status">
          {notice}
        </p>
      )}
      {failure && (
        <p className="field-error" role="alert">
          {failure}
        </p>
      )}
      {loading && <QueryLoading label="Carregando lotes…" />}
      {Boolean(error) && <QueryError error={error} />}
      {!loading && !error && batches.length === 0 && (
        <EmptyState title="Nenhum lote ainda" description="Crie o primeiro lote do período." />
      )}
      {!loading && !error && batches.length > 0 && (
        <DataTable
          rows={batches}
          getKey={(batch) => batch.id}
          columns={[
            { key: "number", header: "Lote", render: (batch) => <strong>{batch.number}</strong> },
            {
              key: "period",
              header: "Período",
              render: (batch) =>
                `${formatDate(batch.periodStart)} a ${formatDate(batch.periodEnd)}`,
            },
            {
              key: "total",
              header: "Total",
              render: (batch) =>
                `${formatCents(batch.totalCents)} · ${batch.entryCount} lançamentos`,
            },
            {
              key: "status",
              header: "Situação",
              render: (batch) => {
                const label = batchStatusLabel(batch.status);
                return (
                  <div>
                    <Badge tone={label.tone}>{label.label}</Badge>
                    {batch.paidAt && (
                      <div className="muted">
                        Pago em {formatDate(batch.paidAt)}
                        {batch.paymentReference ? ` · ${batch.paymentReference}` : ""}
                      </div>
                    )}
                    {batch.cancelReason && (
                      <div className="muted">Motivo: {batch.cancelReason}</div>
                    )}
                  </div>
                );
              },
            },
            {
              key: "actions",
              header: "Ações",
              render: (batch) => (
                <div className="card-actions">
                  {batch.status === "DRAFT" && (
                    <Button
                      onClick={() =>
                        void run(
                          () => approveCommissionBatch(batch.id),
                          `Lote ${batch.number} aprovado.`,
                        )
                      }
                      disabled={busy}
                    >
                      Aprovar
                    </Button>
                  )}
                  {batch.status === "APPROVED" && (
                    <Button
                      onClick={() => {
                        setPanel({ kind: "pay", batch });
                        setPaidAt(today);
                        setReference("");
                        setNotes("");
                      }}
                      disabled={busy}
                    >
                      Marcar como pago
                    </Button>
                  )}
                  {(batch.status === "DRAFT" || batch.status === "APPROVED") && (
                    <Button
                      variant="secondary"
                      onClick={() => {
                        setPanel({ kind: "cancel", batch });
                        setReason("");
                      }}
                      disabled={busy}
                    >
                      Cancelar lote
                    </Button>
                  )}
                </div>
              ),
            },
          ]}
        />
      )}
      {panel?.kind === "pay" && (
        <Card
          title={`Pagamento do lote ${panel.batch.number}`}
          description="O pagamento é feito fora do sistema (banco, PIX ou folha). Aqui fica só o registro."
        >
          <div className="form-grid">
            <label className="field">
              <span className="field-label">Data do pagamento</span>
              <input
                type="date"
                value={paidAt}
                onChange={(event) => setPaidAt(event.target.value)}
              />
            </label>
            <label className="field">
              <span className="field-label">Referência (opcional)</span>
              <input
                value={reference}
                onChange={(event) => setReference(event.target.value)}
                placeholder="Ex.: número do comprovante"
                maxLength={120}
              />
            </label>
            <label className="field">
              <span className="field-label">Observação (opcional)</span>
              <input
                value={notes}
                onChange={(event) => setNotes(event.target.value)}
                maxLength={500}
              />
            </label>
          </div>
          <div className="card-actions">
            <Button variant="secondary" onClick={() => setPanel(null)} disabled={busy}>
              Voltar
            </Button>
            <Button
              onClick={() =>
                void run(
                  () =>
                    markCommissionBatchPaid(panel.batch.id, {
                      paidAt: paidAtInput(paidAt, today),
                      paymentReference: reference,
                      notes,
                    }),
                  `Lote ${panel.batch.number} registrado como pago.`,
                )
              }
              disabled={busy}
            >
              Confirmar pagamento
            </Button>
          </div>
        </Card>
      )}
      {panel?.kind === "cancel" && (
        <Card
          title={`Cancelar o lote ${panel.batch.number}`}
          description="As comissões voltam a ficar a pagar e podem entrar em outro lote. Nada é apagado."
        >
          <label className="field">
            <span className="field-label">Motivo</span>
            <input
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              maxLength={500}
            />
          </label>
          <div className="card-actions">
            <Button variant="secondary" onClick={() => setPanel(null)} disabled={busy}>
              Voltar
            </Button>
            <Button
              onClick={() => {
                if (reason.trim().length < 3) {
                  setFailure("Informe o motivo do cancelamento.");
                  return;
                }
                void run(
                  () => cancelCommissionBatch(panel.batch.id, reason),
                  `Lote ${panel.batch.number} cancelado.`,
                );
              }}
              disabled={busy}
            >
              Confirmar cancelamento
            </Button>
          </div>
        </Card>
      )}
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Relatório por vendedor
// ---------------------------------------------------------------------------

function SellerReportCard({
  tenantSlug,
  context,
  batches,
}: {
  tenantSlug: string;
  context: CommissionContext;
  batches: CommissionBatchRow[];
}) {
  const [mode, setMode] = useState<"PERIOD" | "BATCH">("PERIOD");
  const [period, setPeriod] = useState(() => defaultPeriod(context.today));
  const [batchId, setBatchId] = useState("");
  const [filter, setFilter] = useState<SellerReportFilter | null>(null);
  const [problem, setProblem] = useState<string | null>(null);

  const report = useQuery({
    queryKey: filter
      ? commissionQueryKeys.report(tenantSlug, filter)
      : ["commission-report", tenantSlug, "none"],
    queryFn: () => fetchSellerReport(tenantSlug, filter as SellerReportFilter),
    enabled: filter !== null,
  });

  const show = () => {
    if (mode === "BATCH") {
      if (!batchId) {
        setProblem("Escolha o lote.");
        return;
      }
      setProblem(null);
      setFilter({ batchId });
      return;
    }
    const found = validatePeriod(period.periodStart, period.periodEnd);
    setProblem(found);
    if (!found) setFilter({ ...period });
  };

  const usableBatches = batches.filter((batch) => batch.status !== "CANCELLED");

  return (
    <Card
      title="Relatório por vendedor"
      description={
        context.scope === "ALL"
          ? "Totais de cada vendedor no período ou no lote."
          : "Totais das comissões que você pode ver."
      }
    >
      <div className="form-grid">
        {context.canManage && (
          <label className="field">
            <span className="field-label">Ver por</span>
            <select
              value={mode}
              onChange={(event) => setMode(event.target.value as "PERIOD" | "BATCH")}
            >
              <option value="PERIOD">Período</option>
              <option value="BATCH">Lote</option>
            </select>
          </label>
        )}
        {mode === "PERIOD" ? (
          <>
            <label className="field">
              <span className="field-label">De</span>
              <input
                type="date"
                value={period.periodStart}
                onChange={(event) =>
                  setPeriod((current) => ({ ...current, periodStart: event.target.value }))
                }
              />
            </label>
            <label className="field">
              <span className="field-label">Até</span>
              <input
                type="date"
                value={period.periodEnd}
                onChange={(event) =>
                  setPeriod((current) => ({ ...current, periodEnd: event.target.value }))
                }
              />
            </label>
          </>
        ) : (
          <label className="field">
            <span className="field-label">Lote</span>
            <select value={batchId} onChange={(event) => setBatchId(event.target.value)}>
              <option value="">Escolha o lote</option>
              {usableBatches.map((batch) => (
                <option key={batch.id} value={batch.id}>
                  {batch.number} · {batchStatusLabel(batch.status).label}
                </option>
              ))}
            </select>
          </label>
        )}
      </div>
      <div className="card-actions">
        <Button variant="secondary" onClick={show}>
          Ver relatório
        </Button>
      </div>
      {problem && (
        <p className="field-error" role="alert">
          {problem}
        </p>
      )}
      {filter && report.isLoading && <QueryLoading label="Montando o relatório…" />}
      {filter && report.error && <QueryError error={report.error} />}
      {filter && report.data && report.data.sellers.length === 0 && (
        <EmptyState
          title="Nada no relatório"
          description="Nenhuma comissão neste período ou lote."
        />
      )}
      {filter && report.data && report.data.sellers.length > 0 && (
        <>
          <DataTable
            rows={report.data.sellers}
            getKey={(row) => row.sellerId}
            columns={[
              {
                key: "seller",
                header: "Vendedor",
                render: (row) => (
                  <div>
                    <strong>{row.sellerName}</strong>
                    <div className="muted">{row.teamRole}</div>
                  </div>
                ),
              },
              { key: "entries", header: "Lançamentos", render: (row) => String(row.entries) },
              { key: "gross", header: "Comissões", render: (row) => formatCents(row.grossCents) },
              {
                key: "clawback",
                header: "Descontos",
                render: (row) => formatCents(row.clawbackCents),
              },
              {
                key: "reversed",
                header: "Estornadas",
                render: (row) => formatCents(row.reversedCents),
              },
              {
                key: "net",
                header: "Líquido",
                render: (row) => <strong>{formatCents(row.netCents)}</strong>,
              },
              { key: "paid", header: "Pago", render: (row) => formatCents(row.paidCents) },
            ]}
          />
          <p className="muted">
            Total: {formatCents(report.data.totals.netCents)} líquido,{" "}
            {formatCents(report.data.totals.paidCents)} pago, em {report.data.totals.entries}{" "}
            lançamentos.
          </p>
        </>
      )}
    </Card>
  );
}
