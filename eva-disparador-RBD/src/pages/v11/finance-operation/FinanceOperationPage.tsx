import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  BadgeDollarSign,
  CalendarClock,
  CheckCircle2,
  ClipboardCheck,
  FileText,
  ReceiptText,
  RefreshCw,
  WalletCards,
} from "lucide-react";
import { Link, useSearchParams } from "react-router-dom";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  readFinanceOperation,
  reverseApprovedInternalReceipt,
  reviewFinancialApproval,
  submitFinanceExpense,
  submitInternalReceipt,
  useEvaV11ReadModel,
} from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getFinanceOperationPermissionSummary } from "@/lib/eva/v11/finance-operation-policy";
import { useAuthStore } from "@/stores/authStore";
import { useUserRole } from "@/hooks/useUserRole";
import {
  businessDateOnly,
  formatBusinessDate,
  localDateTimeInputToIso,
  localDateTimeInputValue,
} from "@/lib/eva/business-date";
import { describeError } from "@/lib/eva/conversation-errors";

export type FinanceOperationSection = "contratos" | "receber" | "pagar" | "aprovacoes";

type ContractRow = {
  id: string;
  contract_number: string;
  status: string;
  gross_amount_cents: number;
  starts_at: string | null;
  ends_at: string | null;
  created_at: string;
};

type InstallmentRow = {
  id: string;
  contract_id: string;
  installment_number: number;
  due_date: string;
  amount_cents: number;
  status: string;
};

type PayableRow = {
  id: string;
  description: string;
  supplier_name: string | null;
  due_date: string;
  amount_cents: number;
  status: string;
  approval_status: string | null;
};

type ApprovalRow = {
  id: string;
  kind: "receipt" | "expense" | "franchise_close";
  subject_id: string;
  status: string;
  reason: string | null;
  review_reason: string | null;
  created_at: string;
};

type ReceiptDraft = {
  installment: InstallmentRow;
  amountCents: string;
  paidAt: string;
  reason: string;
  confirmationKey: string;
};

type ReversalDraft = {
  approval: ApprovalRow;
  paymentId: string;
  reason: string;
};

type ExpenseDraft = {
  businessUnitId: string;
  description: string;
  supplierName: string;
  competenceDate: string;
  dueDate: string;
  amountCents: string;
  accountCode: string;
  reason: string;
  idempotencyKey: string;
};

type FinanceBusinessUnit = {
  id: string;
  name: string;
  code: string;
};

type FinanceBusinessUnitsSummary = {
  units: FinanceBusinessUnit[];
};

const sections: Array<{
  key: FinanceOperationSection;
  label: string;
  path: string;
  icon: typeof FileText;
}> = [
  { key: "contratos", label: "Contratos", path: "/financeiro/operacao/contratos", icon: FileText },
  { key: "receber", label: "Receber", path: "/financeiro/operacao/receber", icon: BadgeDollarSign },
  { key: "pagar", label: "Pagar", path: "/financeiro/operacao/pagar", icon: ReceiptText },
  {
    key: "aprovacoes",
    label: "Aprovações",
    path: "/financeiro/operacao/aprovacoes",
    icon: ClipboardCheck,
  },
];

function monthBounds(period: string) {
  const [year, month] = period.split("-").map(Number);
  if (!year || !month) return null;
  const start = new Date(Date.UTC(year, month - 1, 1));
  const end = new Date(Date.UTC(year, month, 1));
  return {
    start: start.toISOString().slice(0, 10),
    end: end.toISOString().slice(0, 10),
  };
}

function statusTone(status: string) {
  if (["paid", "available", "approved", "completed"].includes(status)) return "success" as const;
  if (["overdue", "rejected", "reversed", "refunded"].includes(status)) return "danger" as const;
  if (["pending", "requested", "awaiting_invoice"].includes(status)) return "warning" as const;
  return "neutral" as const;
}

function statusLabel(status: string) {
  const labels: Record<string, string> = {
    active: "Ativo",
    completed: "Concluído",
    pending: "Pendente",
    overdue: "Em atraso",
    paid: "Pago",
    available: "Disponível",
    approved: "Aprovado",
    requested: "Solicitado",
    rejected: "Rejeitado",
    refunded: "Estornado",
    reversed: "Revertido",
  };
  return labels[status] ?? status;
}

const formatDate = (value: string | null) => formatBusinessDate(value);

export function FinanceOperationPage({ section }: { section: FinanceOperationSection }) {
  const userId = useAuthStore((state) => state.user?.id);
  const { isCLevel } = useUserRole();
  const runtime = useEvaV11Runtime();
  const permissions = getFinanceOperationPermissionSummary(runtime.data);
  const empresaId = getSelectedEmpresaId(userId);
  const queryClient = useQueryClient();
  const [searchParams, setSearchParams] = useSearchParams();
  const period = searchParams.get("period") ?? new Date().toISOString().slice(0, 7);
  const bounds = monthBounds(period);
  const queryKey = ["eva-finance-operation", section, empresaId, period];

  const operation = useQuery({
    queryKey,
    enabled: Boolean(empresaId && bounds),
    queryFn: async () => {
      if (!empresaId || !bounds) throw new Error("Operação e período são obrigatórios.");
      return readFinanceOperation({
        empresaId,
        section,
        periodStart: bounds.start,
        periodEnd: bounds.end,
      });
    },
  });

  const businessUnits = useEvaV11ReadModel<FinanceBusinessUnitsSummary>({
    name: "eva_business_units_summary",
    args: empresaId ? { p_empresa_id: empresaId } : {},
    enabled: Boolean(empresaId && (isCLevel || permissions.canRequestEntry)),
    queryOptions: { retry: false },
  });
  const [receiptDraft, setReceiptDraft] = useState<ReceiptDraft | null>(null);
  const [expenseDraft, setExpenseDraft] = useState<ExpenseDraft | null>(null);
  const [reversalDraft, setReversalDraft] = useState<ReversalDraft | null>(null);

  const refreshOperation = async () => {
    await queryClient.invalidateQueries({ queryKey: ["eva-finance-operation"] });
  };

  const review = useMutation({
    mutationFn: reviewFinancialApproval,
    onSuccess: async () => {
      toast.success("Decisão registrada na EVA.");
      await refreshOperation();
    },
    onError: (error) => {
      toast.error(describeError(error, "Não foi possível registrar a decisão."));
    },
  });

  const submitReceipt = useMutation({
    mutationFn: submitInternalReceipt,
    onSuccess: async () => {
      toast.success("Recebimento enviado para aprovação interna.");
      setReceiptDraft(null);
      await refreshOperation();
    },
    onError: (error) => {
      toast.error(describeError(error, "Não foi possível enviar o recebimento."));
    },
  });

  const submitExpense = useMutation({
    mutationFn: submitFinanceExpense,
    onSuccess: async () => {
      toast.success("Despesa enviada para aprovação interna.");
      setExpenseDraft(null);
      await refreshOperation();
    },
    onError: (error) => {
      toast.error(describeError(error, "Não foi possível enviar a despesa."));
    },
  });

  const reverseReceipt = useMutation({
    mutationFn: ({ approval, paymentId, reason }: ReversalDraft) =>
      reverseApprovedInternalReceipt({ approvalId: approval.id, paymentId, reason }),
    onSuccess: async () => {
      toast.success("Recebimento interno revertido.");
      setReversalDraft(null);
      await refreshOperation();
    },
    onError: (error) => {
      toast.error(describeError(error, "Não foi possível reverter o recebimento."));
    },
  });

  const current = sections.find((item) => item.key === section) ?? sections[0];
  const CurrentIcon = current.icon;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Operação financeira"
        description="Contratos, recebimentos, obrigações e aprovações da operação selecionada."
        meta={[
          { label: "Período", value: period, tone: "info" },
          {
            label: "Operação",
            value: empresaId ? "Selecionada" : "Selecione uma operação",
            tone: empresaId ? "success" : "warning",
          },
        ]}
        actions={
          <Button
            variant="outline"
            onClick={() => void operation.refetch()}
            disabled={operation.isFetching}
          >
            <RefreshCw
              className={operation.isFetching ? "mr-2 size-4 animate-spin" : "mr-2 size-4"}
            />
            Atualizar
          </Button>
        }
      />

      <div className="flex flex-col gap-3 border-b border-border pb-4 sm:flex-row sm:items-center sm:justify-between">
        <nav className="flex gap-1 overflow-x-auto" aria-label="Seções de operação financeira">
          {sections.map((item) => {
            const Icon = item.icon;
            return (
              <Button
                key={item.key}
                asChild
                size="sm"
                variant={item.key === section ? "default" : "ghost"}
              >
                <Link to={`${item.path}?period=${period}`}>
                  <Icon className="mr-2 size-4" />
                  {item.label}
                </Link>
              </Button>
            );
          })}
        </nav>
        <label className="flex items-center gap-2 text-sm text-muted-foreground">
          <CalendarClock className="size-4" />
          <span className="sr-only">Período</span>
          <input
            aria-label="Período"
            className="h-9 rounded-md border border-input bg-background px-3 text-sm text-foreground"
            type="month"
            value={period}
            onChange={(event) => {
              const next = new URLSearchParams(searchParams);
              next.set("period", event.target.value);
              setSearchParams(next);
            }}
          />
        </label>
      </div>

      {operation.isLoading ? <V11ReadModelLoading /> : null}
      {operation.isError ? (
        <V11ReadModelError
          message={operation.error instanceof Error ? operation.error.message : undefined}
          onRetry={() => void operation.refetch()}
        />
      ) : null}
      {!operation.isLoading && !operation.isError && section === "contratos" ? (
        <ContractsSection items={operation.data?.contracts ?? []} />
      ) : null}
      {!operation.isLoading && !operation.isError && section === "receber" ? (
        <ReceivablesSection
          items={operation.data?.installments ?? []}
          canSubmit={permissions.canRequestEntry}
          onSubmit={(installment) =>
            setReceiptDraft({
              installment,
              amountCents: String(installment.amount_cents),
              paidAt: localDateTimeInputValue(),
              reason: "",
              confirmationKey: crypto.randomUUID(),
            })
          }
        />
      ) : null}
      {!operation.isLoading && !operation.isError && section === "pagar" ? (
        <PayablesSection
          items={operation.data?.payables ?? []}
          canSubmit={permissions.canRequestEntry}
          onNewExpense={() => {
            const businessUnit = businessUnits.data?.units[0];
            if (!businessUnit) {
              toast.error("Nenhuma unidade financeira disponível para registrar a despesa.");
              return;
            }
            const today = businessDateOnly();
            setExpenseDraft({
              businessUnitId: businessUnit.id,
              description: "",
              supplierName: "",
              competenceDate: today,
              dueDate: today,
              amountCents: "",
              accountCode: "",
              reason: "",
              idempotencyKey: crypto.randomUUID(),
            });
          }}
        />
      ) : null}
      {!operation.isLoading && !operation.isError && section === "aprovacoes" ? (
        <ApprovalsSection
          items={operation.data?.approvals ?? []}
          canReview={permissions.canApprove}
          canReverse={permissions.canReverse}
          reviewing={review.isPending || reverseReceipt.isPending}
          onReview={(input) => review.mutateAsync(input)}
          onReverse={(approval) => setReversalDraft({ approval, paymentId: "", reason: "" })}
        />
      ) : null}

      <GlassCard className="flex items-start gap-3 p-4">
        <CurrentIcon className="mt-0.5 size-5 text-primary" />
        <p className="text-sm text-muted-foreground">
          Esta tela usa apenas dados e comandos internos da EVA. Aprovações passam pelas RPCs V11;
          nenhum botão desta rota chama Asaas, Pix ou outro serviço externo.
        </p>
      </GlassCard>
      {permissions.readOnlyMarketingManager ? (
        <GlassCard className="p-4 text-sm text-muted-foreground">
          Seu escopo de gerente de marketing permite consultar relatórios e indicadores financeiros.
          Lançamento, solicitação, aprovação, execução de pagamento e reversão permanecem
          indisponíveis.
        </GlassCard>
      ) : null}
      <ReceiptSubmissionDialog
        draft={receiptDraft}
        submitting={submitReceipt.isPending}
        onClose={() => setReceiptDraft(null)}
        onChange={setReceiptDraft}
        onSubmit={() => {
          if (!receiptDraft || !empresaId || !receiptDraft.reason.trim()) {
            toast.error("Informe o motivo do recebimento.");
            return;
          }
          const amountCents = Number(receiptDraft.amountCents);
          if (!Number.isInteger(amountCents) || amountCents <= 0) {
            toast.error("Informe um valor válido em centavos.");
            return;
          }
          const paidAtIso = localDateTimeInputToIso(receiptDraft.paidAt);
          if (!paidAtIso) {
            toast.error("Informe a data e a hora do recebimento.");
            return;
          }
          void submitReceipt.mutateAsync({
            empresaId,
            installmentId: receiptDraft.installment.id,
            amountCents,
            paidAt: paidAtIso,
            confirmationKey: receiptDraft.confirmationKey,
            reason: receiptDraft.reason.trim(),
          });
        }}
      />
      <ExpenseSubmissionDialog
        draft={expenseDraft}
        units={businessUnits.data?.units ?? []}
        submitting={submitExpense.isPending}
        onClose={() => setExpenseDraft(null)}
        onChange={setExpenseDraft}
        onSubmit={() => {
          if (
            !expenseDraft ||
            !empresaId ||
            !expenseDraft.description.trim() ||
            !expenseDraft.reason.trim()
          ) {
            toast.error("Informe a descrição e o motivo da despesa.");
            return;
          }
          const amountCents = Number(expenseDraft.amountCents);
          if (
            !Number.isInteger(amountCents) ||
            amountCents <= 0 ||
            !expenseDraft.accountCode.trim()
          ) {
            toast.error("Informe um valor em centavos e a conta contábil.");
            return;
          }
          void submitExpense.mutateAsync({
            empresaId,
            businessUnitId: expenseDraft.businessUnitId,
            description: expenseDraft.description.trim(),
            supplierName: expenseDraft.supplierName.trim(),
            competenceDate: expenseDraft.competenceDate,
            dueDate: expenseDraft.dueDate,
            amountCents,
            accountCode: expenseDraft.accountCode.trim(),
            reason: expenseDraft.reason.trim(),
            idempotencyKey: expenseDraft.idempotencyKey,
          });
        }}
      />
      <ReceiptReversalDialog
        draft={reversalDraft}
        reversing={reverseReceipt.isPending}
        onClose={() => setReversalDraft(null)}
        onChange={setReversalDraft}
        onSubmit={() => {
          if (!reversalDraft || !reversalDraft.reason.trim() || !reversalDraft.paymentId.trim()) {
            toast.error("Informe o identificador exato do pagamento e o motivo da reversão.");
            return;
          }
          void reverseReceipt.mutateAsync({
            ...reversalDraft,
            paymentId: reversalDraft.paymentId.trim(),
            reason: reversalDraft.reason.trim(),
          });
        }}
      />
    </div>
  );
}

function EmptyOperation({ title, description }: { title: string; description: string }) {
  return (
    <GlassCard className="p-8 text-center">
      <CheckCircle2 className="mx-auto size-7 text-muted-foreground" />
      <h2 className="mt-3 font-semibold">{title}</h2>
      <p className="mx-auto mt-2 max-w-md text-sm text-muted-foreground">{description}</p>
    </GlassCard>
  );
}

function ContractsSection({ items }: { items: ContractRow[] }) {
  if (!items.length) {
    return (
      <EmptyOperation
        title="Nenhum contrato no período"
        description="Contratos criados pela EVA aparecerão aqui com situação e valor contratado."
      />
    );
  }

  return (
    <div className="grid gap-3 lg:grid-cols-2">
      {items.map((item) => (
        <GlassCard key={item.id} className="p-5">
          <div className="flex items-start justify-between gap-3">
            <div>
              <p className="font-semibold">{item.contract_number}</p>
              <p className="mt-1 text-sm text-muted-foreground">
                Criado em {formatDate(item.created_at)}
              </p>
            </div>
            <StatusBadge tone={statusTone(item.status)}>{statusLabel(item.status)}</StatusBadge>
          </div>
          <div className="mt-5 grid grid-cols-2 gap-3 text-sm">
            <div>
              <p className="text-muted-foreground">Valor contratado</p>
              <p className="font-semibold">{formatMoneyCents(item.gross_amount_cents)}</p>
            </div>
            <div>
              <p className="text-muted-foreground">Início</p>
              <p className="font-medium">{formatDate(item.starts_at)}</p>
            </div>
          </div>
        </GlassCard>
      ))}
    </div>
  );
}

function ReceivablesSection({
  items,
  canSubmit,
  onSubmit,
}: {
  items: InstallmentRow[];
  canSubmit: boolean;
  onSubmit: (installment: InstallmentRow) => void;
}) {
  if (!items.length) {
    return (
      <EmptyOperation
        title="Nenhuma parcela no período"
        description="Parcelas, vencimentos e recebimentos confirmados aparecerão nesta fila."
      />
    );
  }

  return (
    <div className="space-y-3">
      {items.map((item) => (
        <GlassCard
          key={item.id}
          className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between"
        >
          <div>
            <p className="font-semibold">Parcela {item.installment_number}</p>
            <p className="text-sm text-muted-foreground">Vencimento {formatDate(item.due_date)}</p>
          </div>
          <div className="flex items-center justify-between gap-3 sm:justify-end">
            <p className="font-semibold">{formatMoneyCents(item.amount_cents)}</p>
            <StatusBadge tone={statusTone(item.status)}>{statusLabel(item.status)}</StatusBadge>
            {canSubmit && ["pending", "partial", "overdue"].includes(item.status) ? (
              <Button size="sm" onClick={() => onSubmit(item)}>
                Registrar recebimento
              </Button>
            ) : null}
          </div>
        </GlassCard>
      ))}
    </div>
  );
}

function PayablesSection({
  items,
  canSubmit,
  onNewExpense,
}: {
  items: PayableRow[];
  canSubmit: boolean;
  onNewExpense: () => void;
}) {
  return (
    <div className="space-y-3">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-muted-foreground">
          Despesas entram na aprovação interna antes de gerar qualquer obrigação.
        </p>
        {canSubmit ? (
          <Button size="sm" onClick={onNewExpense}>
            Nova despesa
          </Button>
        ) : null}
      </div>
      {!items.length ? (
        <EmptyOperation
          title="Nenhuma obrigação no período"
          description="Despesas e contas a pagar registradas na EVA aparecerão nesta fila."
        />
      ) : null}
      {items.map((item) => (
        <GlassCard
          key={item.id}
          className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between"
        >
          <div>
            <p className="font-semibold">{item.description}</p>
            <p className="text-sm text-muted-foreground">
              {item.supplier_name ?? "Fornecedor não informado"} · vence em{" "}
              {formatDate(item.due_date)}
            </p>
          </div>
          <div className="flex items-center justify-between gap-3 sm:justify-end">
            <p className="font-semibold">{formatMoneyCents(item.amount_cents)}</p>
            <StatusBadge tone={statusTone(item.approval_status ?? item.status)}>
              {statusLabel(item.approval_status ?? item.status)}
            </StatusBadge>
          </div>
        </GlassCard>
      ))}
    </div>
  );
}

function ApprovalsSection({
  items,
  canReview,
  canReverse,
  reviewing,
  onReview,
  onReverse,
}: {
  items: ApprovalRow[];
  canReview: boolean;
  canReverse: boolean;
  reviewing: boolean;
  onReview: (input: {
    approvalId: string;
    decision: "approved" | "rejected";
    reason: string;
  }) => Promise<unknown>;
  onReverse: (approval: ApprovalRow) => void;
}) {
  const [selected, setSelected] = useState<ApprovalRow | null>(null);
  const [reason, setReason] = useState("");

  const decide = async (decision: "approved" | "rejected") => {
    if (!selected || !reason.trim()) {
      toast.error("Informe o motivo da decisão.");
      return;
    }
    await onReview({ approvalId: selected.id, decision, reason: reason.trim() });
    setSelected(null);
    setReason("");
  };

  if (!items.length) {
    return (
      <EmptyOperation
        title="Nenhuma aprovação pendente"
        description="Solicitações internas elegíveis aparecerão nesta caixa de entrada."
      />
    );
  }

  return (
    <>
      <div className="space-y-3">
        {items.map((item) => (
          <GlassCard
            key={item.id}
            className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between"
          >
            <div>
              <p className="font-semibold">
                {item.kind === "receipt"
                  ? "Recebimento interno"
                  : item.kind === "expense"
                    ? "Despesa interna"
                    : "Fechamento de franquia"}
              </p>
              <p className="text-sm text-muted-foreground">
                {item.reason || "Sem justificativa"} · {formatDate(item.created_at)}
              </p>
              {item.kind === "franchise_close" ? (
                <p role="status" className="mt-1 text-sm text-warning dark:text-warning">
                  Base pendente de verificação: NF MobiMedical emitida e reconciliada e custo real
                  LSX por vida. Estado registrado: {statusLabel(item.status)}. Aprovação e liberação
                  bloqueadas.
                </p>
              ) : null}
            </div>
            <div className="flex items-center gap-3 sm:justify-end">
              <StatusBadge
                tone={item.kind === "franchise_close" ? "warning" : statusTone(item.status)}
              >
                {item.kind === "franchise_close" ? "Base não verificada" : statusLabel(item.status)}
              </StatusBadge>
              {canReview && item.kind !== "franchise_close" && item.status === "pending" ? (
                <Button size="sm" onClick={() => setSelected(item)} disabled={reviewing}>
                  Revisar
                </Button>
              ) : null}
              {canReverse && item.kind === "receipt" && item.status === "approved" ? (
                <Button
                  size="sm"
                  variant="outline"
                  onClick={() => onReverse(item)}
                  disabled={reviewing}
                >
                  Reverter recebimento
                </Button>
              ) : null}
            </div>
          </GlassCard>
        ))}
      </div>

      <Dialog open={Boolean(selected)} onOpenChange={(open) => !open && setSelected(null)}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Revisar solicitação interna</DialogTitle>
            <DialogDescription>
              A decisão é auditada e não aciona transferência, cobrança ou provedor externo.
            </DialogDescription>
          </DialogHeader>
          <Textarea
            value={reason}
            onChange={(event) => setReason(event.target.value)}
            placeholder="Motivo da decisão"
            aria-label="Motivo da decisão"
          />
          <DialogFooter>
            <Button
              type="button"
              variant="outline"
              onClick={() => void decide("rejected")}
              disabled={reviewing}
            >
              Rejeitar
            </Button>
            <Button type="button" onClick={() => void decide("approved")} disabled={reviewing}>
              Aprovar
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}

function ReceiptSubmissionDialog({
  draft,
  submitting,
  onClose,
  onChange,
  onSubmit,
}: {
  draft: ReceiptDraft | null;
  submitting: boolean;
  onClose: () => void;
  onChange: (draft: ReceiptDraft | null) => void;
  onSubmit: () => void;
}) {
  return (
    <Dialog open={Boolean(draft)} onOpenChange={(open) => !open && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Registrar recebimento interno</DialogTitle>
          <DialogDescription>
            O recebimento entra em aprovação e não gera cobrança, transferência ou chamada a
            provedor.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-3">
          <label className="grid gap-1 text-sm font-medium">
            Valor em centavos
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              inputMode="numeric"
              value={draft?.amountCents ?? ""}
              onChange={(event) =>
                draft &&
                onChange({ ...draft, amountCents: event.target.value.replace(/[^0-9]/g, "") })
              }
            />
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Data e hora
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              type="datetime-local"
              value={draft?.paidAt ?? ""}
              onChange={(event) => draft && onChange({ ...draft, paidAt: event.target.value })}
            />
          </label>
          <Textarea
            value={draft?.reason ?? ""}
            onChange={(event) => draft && onChange({ ...draft, reason: event.target.value })}
            placeholder="Motivo do recebimento"
            aria-label="Motivo do recebimento"
          />
        </div>
        <DialogFooter>
          <Button type="button" variant="outline" onClick={onClose} disabled={submitting}>
            Cancelar
          </Button>
          <Button type="button" onClick={onSubmit} disabled={submitting}>
            Enviar para aprovação
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function ExpenseSubmissionDialog({
  draft,
  units,
  submitting,
  onClose,
  onChange,
  onSubmit,
}: {
  draft: ExpenseDraft | null;
  units: FinanceBusinessUnit[];
  submitting: boolean;
  onClose: () => void;
  onChange: (draft: ExpenseDraft | null) => void;
  onSubmit: () => void;
}) {
  return (
    <Dialog open={Boolean(draft)} onOpenChange={(open) => !open && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Nova despesa interna</DialogTitle>
          <DialogDescription>
            A EVA envia esta despesa para aprovação. Nenhum pagamento, Pix ou provedor é acionado.
          </DialogDescription>
        </DialogHeader>
        <div className="grid gap-3 sm:grid-cols-2">
          <label className="grid gap-1 text-sm font-medium sm:col-span-2">
            Descrição
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              value={draft?.description ?? ""}
              onChange={(event) => draft && onChange({ ...draft, description: event.target.value })}
            />
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Unidade
            <select
              className="h-10 rounded-md border border-input bg-background px-3"
              value={draft?.businessUnitId ?? ""}
              onChange={(event) =>
                draft && onChange({ ...draft, businessUnitId: event.target.value })
              }
            >
              {units.map((unit) => (
                <option key={unit.id} value={unit.id}>
                  {unit.code} - {unit.name}
                </option>
              ))}
            </select>
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Fornecedor
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              value={draft?.supplierName ?? ""}
              onChange={(event) =>
                draft && onChange({ ...draft, supplierName: event.target.value })
              }
            />
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Competência
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              type="date"
              value={draft?.competenceDate ?? ""}
              onChange={(event) =>
                draft && onChange({ ...draft, competenceDate: event.target.value })
              }
            />
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Vencimento
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              type="date"
              value={draft?.dueDate ?? ""}
              onChange={(event) => draft && onChange({ ...draft, dueDate: event.target.value })}
            />
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Valor em centavos
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              inputMode="numeric"
              value={draft?.amountCents ?? ""}
              onChange={(event) =>
                draft &&
                onChange({ ...draft, amountCents: event.target.value.replace(/[^0-9]/g, "") })
              }
            />
          </label>
          <label className="grid gap-1 text-sm font-medium">
            Conta contábil
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              value={draft?.accountCode ?? ""}
              onChange={(event) => draft && onChange({ ...draft, accountCode: event.target.value })}
            />
          </label>
          <label className="grid gap-1 text-sm font-medium sm:col-span-2">
            Motivo
            <Textarea
              value={draft?.reason ?? ""}
              onChange={(event) => draft && onChange({ ...draft, reason: event.target.value })}
              aria-label="Motivo da despesa"
            />
          </label>
        </div>
        <DialogFooter>
          <Button type="button" variant="outline" onClick={onClose} disabled={submitting}>
            Cancelar
          </Button>
          <Button type="button" onClick={onSubmit} disabled={submitting}>
            Enviar para aprovação
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function ReceiptReversalDialog({
  draft,
  reversing,
  onClose,
  onChange,
  onSubmit,
}: {
  draft: ReversalDraft | null;
  reversing: boolean;
  onClose: () => void;
  onChange: (draft: ReversalDraft | null) => void;
  onSubmit: () => void;
}) {
  return (
    <Dialog open={Boolean(draft)} onOpenChange={(open) => !open && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Reverter recebimento interno</DialogTitle>
          <DialogDescription>
            A reversão desfaz somente o pagamento interno elegível e seus efeitos financeiros
            auditáveis.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-3">
          <label className="grid gap-1 text-sm font-medium">
            Identificador do pagamento
            <input
              className="h-10 rounded-md border border-input bg-background px-3"
              value={draft?.paymentId ?? ""}
              onChange={(event) => draft && onChange({ ...draft, paymentId: event.target.value })}
              placeholder="UUID do pagamento interno aprovado"
              aria-label="Identificador do pagamento"
            />
          </label>
          <Textarea
            value={draft?.reason ?? ""}
            onChange={(event) => draft && onChange({ ...draft, reason: event.target.value })}
            placeholder="Motivo da reversão"
            aria-label="Motivo da reversão"
          />
        </div>
        <DialogFooter>
          <Button type="button" variant="outline" onClick={onClose} disabled={reversing}>
            Cancelar
          </Button>
          <Button type="button" onClick={onSubmit} disabled={reversing}>
            Confirmar reversão
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
