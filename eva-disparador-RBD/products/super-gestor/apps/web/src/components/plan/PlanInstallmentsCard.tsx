import { useState, type FormEvent } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { HandCoins } from "lucide-react";
import { Badge, Button, Card, EmptyState, Field } from "../ui";
import { DataTable } from "../DataTable";
import { QueryError, QueryLoading } from "../QueryState";
import { formatCents, formatDateBr } from "../imports/celomar/parsers";
import { useAuth } from "../../auth/AuthProvider";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { useMyAccess } from "../../lib/my-permissions";
import {
  canRecordOffline,
  emptyOfflinePaymentForm,
  installmentStatusText,
  loadFamilyInstallments,
  newOfflinePaymentKey,
  paidAtFor,
  paymentChannelOptions,
  paymentMethodOptions,
  recordOfflinePayment,
  todaySaoPaulo,
  validateOfflinePayment,
  type OfflinePaymentErrors,
  type OfflinePaymentForm,
  type PlanInstallment,
} from "../../lib/plan-installments";

/**
 * Mensalidades do plano da família, com a baixa manual no balcão. Só entra na
 * visão 360 da empresa de planos com o banco conectado (quem chama confere).
 * O botão aparece só para quem tem finance.write; o banco confere de novo.
 */
export function PlanInstallmentsCard({ customerAccountId }: { customerAccountId: string }) {
  const { tenant } = useTenantRuntime();
  const { user } = useAuth();
  const access = useMyAccess(tenant.slug, user?.id);
  const canWrite = access.data?.permissions.has("finance.write") === true;
  const queryClient = useQueryClient();
  const queryKey = ["plan-installments", customerAccountId];
  const query = useQuery({
    queryKey,
    queryFn: () => loadFamilyInstallments(customerAccountId),
  });
  const [selected, setSelected] = useState<PlanInstallment | null>(null);
  const [notice, setNotice] = useState("");

  const installments = query.data?.installments ?? [];
  return (
    <Card
      title="Mensalidades do plano"
      description="Mensalidades da família. Pagamento feito no balcão ou ao cobrador é registrado aqui."
    >
      {notice && (
        <p className="form-status" role="status">
          {notice}
        </p>
      )}
      {query.isLoading && <QueryLoading label="Carregando mensalidades…" />}
      {query.error && <QueryError error={query.error} />}
      {!query.isLoading && !query.error && installments.length === 0 && (
        <EmptyState
          title="Nenhuma mensalidade"
          description="As mensalidades aparecem aqui quando o plano da família estiver no sistema de cobrança."
        />
      )}
      {!query.isLoading && !query.error && installments.length > 0 && (
        <DataTable
          rows={installments}
          getKey={(row) => row.id}
          columns={[
            {
              key: "description",
              header: "Mensalidade",
              render: (row) => `${row.description} · ${row.agreementNumber}`,
            },
            {
              key: "due",
              header: "Vencimento",
              render: (row) => (row.dueDate ? formatDateBr(row.dueDate) : "—"),
            },
            { key: "open", header: "Saldo", render: (row) => formatCents(row.openCents) },
            {
              key: "status",
              header: "Situação",
              render: (row) => (
                <Badge tone={installmentStatusText[row.status].tone}>
                  {installmentStatusText[row.status].label}
                </Badge>
              ),
            },
            {
              key: "action",
              header: "",
              render: (row) =>
                canWrite && canRecordOffline(row.status) ? (
                  <Button
                    variant="secondary"
                    onClick={() => {
                      setNotice("");
                      setSelected(row);
                    }}
                  >
                    <HandCoins size={15} /> Registrar pagamento no balcão
                  </Button>
                ) : null,
            },
          ]}
        />
      )}
      {selected && query.data && (
        <OfflinePaymentPanel
          key={selected.id}
          installment={selected}
          organizationId={query.data.organizationId}
          onCancel={() => setSelected(null)}
          onDone={(message) => {
            setSelected(null);
            setNotice(message);
            void queryClient.invalidateQueries({ queryKey });
          }}
        />
      )}
    </Card>
  );
}

function OfflinePaymentPanel({
  installment,
  organizationId,
  onCancel,
  onDone,
}: {
  installment: PlanInstallment;
  organizationId: string;
  onCancel: () => void;
  onDone: (message: string) => void;
}) {
  const today = todaySaoPaulo();
  const [form, setForm] = useState<OfflinePaymentForm>(() =>
    emptyOfflinePaymentForm(installment, today),
  );
  const [errors, setErrors] = useState<OfflinePaymentErrors>({});
  const [failure, setFailure] = useState("");
  const [saving, setSaving] = useState(false);
  // Uma chave por tentativa de baixa: clicar duas vezes não registra duas vezes.
  const [idempotencyKey] = useState(newOfflinePaymentKey);

  function update<K extends keyof OfflinePaymentForm>(key: K, value: OfflinePaymentForm[K]) {
    setForm((current) => ({ ...current, [key]: value }));
  }

  async function submit(event: FormEvent) {
    event.preventDefault();
    setFailure("");
    const { errors: found, amountCents } = validateOfflinePayment(form, today);
    setErrors(found);
    if (Object.keys(found).length > 0 || !form.paymentMethod) return;
    setSaving(true);
    try {
      const result = await recordOfflinePayment({
        organizationId,
        installmentId: installment.id,
        amountCents,
        paidAt: paidAtFor(form.paidDate, today),
        paymentMethod: form.paymentMethod,
        channel: form.channel,
        collectedBy: form.collectedBy,
        receiptNumber: form.receiptNumber,
        notes: form.notes,
        idempotencyKey,
      });
      onDone(
        result.duplicate === true
          ? "Este pagamento já estava registrado. Nada foi lançado de novo."
          : `Pagamento de ${formatCents(amountCents)} registrado na mensalidade.`,
      );
    } catch (error) {
      setFailure(
        error instanceof Error ? error.message : "Não foi possível registrar o pagamento.",
      );
    } finally {
      setSaving(false);
    }
  }

  return (
    <form
      className="page-stack"
      aria-label="Registrar pagamento no balcão"
      onSubmit={(event) => void submit(event)}
    >
      <h3>Registrar pagamento no balcão</h3>
      <p className="muted">
        {installment.description} · vencimento{" "}
        {installment.dueDate ? formatDateBr(installment.dueDate) : "—"} · saldo{" "}
        {formatCents(installment.openCents)}. Se a mensalidade estiver vencida, o sistema soma multa
        e juros das regras do plano; o valor recebido pode cobrir esse acréscimo.
      </p>
      <div className="form-grid">
        <Field label="Valor recebido (R$)" error={errors.amount}>
          <input
            inputMode="decimal"
            value={form.amount}
            onChange={(event) => update("amount", event.target.value)}
          />
        </Field>
        <Field label="Data do pagamento" error={errors.paidDate}>
          <input
            type="date"
            max={today}
            value={form.paidDate}
            onChange={(event) => update("paidDate", event.target.value)}
          />
        </Field>
        <Field label="Forma de pagamento" error={errors.paymentMethod}>
          <select
            value={form.paymentMethod}
            onChange={(event) =>
              update("paymentMethod", event.target.value as OfflinePaymentForm["paymentMethod"])
            }
          >
            <option value="">Escolha</option>
            {paymentMethodOptions.map((option) => (
              <option key={option.value} value={option.value}>
                {option.label}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Canal">
          <select
            value={form.channel}
            onChange={(event) =>
              update("channel", event.target.value as OfflinePaymentForm["channel"])
            }
          >
            {paymentChannelOptions.map((option) => (
              <option key={option.value} value={option.value}>
                {option.label}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Cobrador" hint="Quem recebeu o dinheiro." error={errors.collectedBy}>
          <input
            maxLength={120}
            value={form.collectedBy}
            onChange={(event) => update("collectedBy", event.target.value)}
          />
        </Field>
        <Field label="Número do recibo" error={errors.receiptNumber}>
          <input
            maxLength={60}
            value={form.receiptNumber}
            onChange={(event) => update("receiptNumber", event.target.value)}
          />
        </Field>
        <Field label="Observação" error={errors.notes}>
          <input
            maxLength={500}
            value={form.notes}
            onChange={(event) => update("notes", event.target.value)}
          />
        </Field>
      </div>
      <p className="muted">
        Comprovante em arquivo ainda não pode ser anexado aqui: guarde o recibo em papel e anote o
        número.
      </p>
      {failure && (
        <p className="field-error" role="alert">
          {failure}
        </p>
      )}
      <div className="card-actions">
        <Button type="button" variant="secondary" onClick={onCancel} disabled={saving}>
          Cancelar
        </Button>
        <Button type="submit" disabled={saving}>
          {saving ? "Registrando…" : "Confirmar pagamento"}
        </Button>
      </div>
    </form>
  );
}
