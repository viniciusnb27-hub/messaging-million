import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { ArrowDown, ArrowUp, Plus, Trash2 } from "lucide-react";
import { Badge, Button, Card, EmptyState, Field } from "../components/ui";
import { QueryError, QueryLoading } from "../components/QueryState";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import {
  configureAssistanceSteps,
  loadAssistanceContext,
  updateAssistanceSettings,
  type AssistanceContext,
} from "../lib/funeral-assistance";
import {
  MAX_STEPS,
  parseTolerance,
  rowsFromTemplates,
  stepsForSave,
  validateSteps,
  type StepRow,
} from "../lib/assistance-config";

/**
 * Etapas da assistência funeral e tolerância de atraso (frente J3). Só o
 * administrador (admin.full) vê e edita; o banco confere de novo. A rota só
 * abre para empresa de planos com o módulo funeral_assistance.
 */
export function AssistanceStepsPage() {
  const { tenant } = useTenantRuntime();
  if (env.useMocks) {
    return (
      <Card title="Etapas da assistência funeral">
        <EmptyState
          title="Disponível com o banco conectado"
          description="Na demonstração as etapas e a tolerância de atraso não são gravadas."
        />
      </Card>
    );
  }
  return <ConnectedAssistanceSteps tenantSlug={tenant.slug} />;
}

function ConnectedAssistanceSteps({ tenantSlug }: { tenantSlug: string }) {
  const query = useQuery({
    queryKey: ["assistance", "context", tenantSlug],
    queryFn: () => loadAssistanceContext(tenantSlug),
  });
  if (query.isLoading) return <QueryLoading label="Carregando configuração…" />;
  if (query.error) return <QueryError error={query.error} />;
  const context = query.data;
  if (!context?.canConfigure) {
    return (
      <Card title="Etapas da assistência funeral">
        <EmptyState
          title="Só o administrador configura a assistência"
          description="Peça a quem administra a empresa para alterar as etapas ou a tolerância de atraso."
        />
      </Card>
    );
  }
  return (
    <div className="page-stack">
      <ToleranceCard context={context} tenantSlug={tenantSlug} />
      <StepsCard context={context} tenantSlug={tenantSlug} />
    </div>
  );
}

function ToleranceCard({
  context,
  tenantSlug,
}: {
  context: AssistanceContext;
  tenantSlug: string;
}) {
  const queryClient = useQueryClient();
  const [value, setValue] = useState(
    context.overdueToleranceDays === null ? "" : String(context.overdueToleranceDays),
  );
  const [confirmed, setConfirmed] = useState(!context.tolerancePendingClient);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [saving, setSaving] = useState(false);

  async function save() {
    setNotice("");
    const parsed = parseTolerance(value);
    if (parsed.error) {
      setError(parsed.error);
      return;
    }
    setError("");
    setSaving(true);
    try {
      await updateAssistanceSettings(context.organizationId, parsed.days, confirmed);
      setNotice("Tolerância de atraso salva.");
      await queryClient.invalidateQueries({ queryKey: ["assistance", "context", tenantSlug] });
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Não foi possível salvar.");
    } finally {
      setSaving(false);
    }
  }

  return (
    <Card
      title="Tolerância de atraso"
      description="Quantos dias de mensalidade vencida ainda dão direito à assistência. Vazio = pendente: qualquer fatura vencida nega o direito e cabe exceção."
      action={
        context.tolerancePendingClient ? (
          <Badge tone="warning">Pendente do cliente</Badge>
        ) : (
          <Badge tone="success">Confirmada pelo cliente</Badge>
        )
      }
    >
      <div className="form-grid">
        <Field label="Dias de tolerância" error={error}>
          <input
            inputMode="numeric"
            value={value}
            placeholder="Pendente"
            onChange={(event) => setValue(event.target.value)}
          />
        </Field>
        <label className="checkbox-row">
          <input
            type="checkbox"
            checked={confirmed}
            onChange={(event) => setConfirmed(event.target.checked)}
          />
          <span>Valor confirmado pelo cliente</span>
        </label>
      </div>
      {notice && (
        <p className="form-status" role="status">
          {notice}
        </p>
      )}
      <div className="card-actions">
        <Button disabled={saving} onClick={() => void save()}>
          {saving ? "Salvando…" : "Salvar tolerância"}
        </Button>
      </div>
    </Card>
  );
}

let nextKey = 0;

function StepsCard({ context, tenantSlug }: { context: AssistanceContext; tenantSlug: string }) {
  const queryClient = useQueryClient();
  const [rows, setRows] = useState<StepRow[]>(() => rowsFromTemplates(context.steps));
  const [confirmed, setConfirmed] = useState(
    context.steps.length > 0 && context.steps.every((step) => !step.pendingClient),
  );
  const [errors, setErrors] = useState<string[]>([]);
  const [notice, setNotice] = useState("");
  const [saving, setSaving] = useState(false);
  const pending = context.steps.some((step) => step.pendingClient);

  function update(index: number, patch: Partial<StepRow>) {
    setRows((current) => current.map((row, at) => (at === index ? { ...row, ...patch } : row)));
  }

  function move(index: number, delta: number) {
    setRows((current) => {
      const target = index + delta;
      if (target < 0 || target >= current.length) return current;
      const next = [...current];
      const [row] = next.splice(index, 1);
      if (row) next.splice(target, 0, row);
      return next;
    });
  }

  function add() {
    nextKey += 1;
    setRows((current) => [
      ...current,
      {
        key: `nova-${nextKey}`,
        code: "",
        name: "",
        description: "",
        required: true,
        existing: false,
      },
    ]);
  }

  async function save() {
    setNotice("");
    const found = validateSteps(rows);
    setErrors(found);
    if (found.length > 0) return;
    setSaving(true);
    try {
      await configureAssistanceSteps(context.organizationId, stepsForSave(rows), confirmed);
      setNotice("Etapas salvas. Atendimentos novos já usam esta lista.");
      await queryClient.invalidateQueries({ queryKey: ["assistance", "context", tenantSlug] });
    } catch (failure) {
      setErrors([failure instanceof Error ? failure.message : "Não foi possível salvar."]);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Card
      title="Etapas do atendimento"
      description="Ordem das etapas de cada atendimento novo. Etapa retirada da lista fica inativa; nada é apagado."
      action={
        pending ? (
          <Badge tone="warning">Pendente do cliente</Badge>
        ) : (
          <Badge tone="success">Confirmadas pelo cliente</Badge>
        )
      }
    >
      <ol className="page-stack" aria-label="Etapas do atendimento">
        {rows.map((row, index) => (
          <li key={row.key} aria-label={`Etapa ${index + 1}`}>
            <div className="form-grid">
              <Field label={`Etapa ${index + 1}: nome`}>
                <input
                  maxLength={120}
                  value={row.name}
                  onChange={(event) => update(index, { name: event.target.value })}
                />
              </Field>
              <Field label="Descrição">
                <input
                  maxLength={300}
                  value={row.description}
                  onChange={(event) => update(index, { description: event.target.value })}
                />
              </Field>
              <label className="checkbox-row">
                <input
                  type="checkbox"
                  checked={row.required}
                  onChange={(event) => update(index, { required: event.target.checked })}
                />
                <span>Obrigatória</span>
              </label>
            </div>
            <div className="card-actions">
              <Button
                variant="ghost"
                aria-label={`Subir etapa ${index + 1}`}
                disabled={index === 0}
                onClick={() => move(index, -1)}
              >
                <ArrowUp size={15} />
              </Button>
              <Button
                variant="ghost"
                aria-label={`Descer etapa ${index + 1}`}
                disabled={index === rows.length - 1}
                onClick={() => move(index, 1)}
              >
                <ArrowDown size={15} />
              </Button>
              <Button
                variant="ghost"
                aria-label={`Retirar etapa ${index + 1}`}
                onClick={() => setRows((current) => current.filter((_, at) => at !== index))}
              >
                <Trash2 size={15} />
              </Button>
            </div>
          </li>
        ))}
      </ol>
      <div className="card-actions">
        <Button variant="secondary" disabled={rows.length >= MAX_STEPS} onClick={add}>
          <Plus size={15} /> Adicionar etapa
        </Button>
      </div>
      <label className="checkbox-row">
        <input
          type="checkbox"
          checked={confirmed}
          onChange={(event) => setConfirmed(event.target.checked)}
        />
        <span>Etapas confirmadas pelo cliente</span>
      </label>
      {errors.length > 0 && (
        <ul className="field-error" role="alert">
          {errors.map((error) => (
            <li key={error}>{error}</li>
          ))}
        </ul>
      )}
      {notice && (
        <p className="form-status" role="status">
          {notice}
        </p>
      )}
      <div className="card-actions">
        <Button disabled={saving} onClick={() => void save()}>
          {saving ? "Salvando…" : "Salvar etapas"}
        </Button>
      </div>
    </Card>
  );
}
