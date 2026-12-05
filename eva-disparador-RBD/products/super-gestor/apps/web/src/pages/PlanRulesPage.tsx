import { useMemo, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Pencil } from "lucide-react";
import { Badge, Button, Card, EmptyState } from "../components/ui";
import { QueryError, QueryLoading } from "../components/QueryState";
import { useAuth } from "../auth/AuthProvider";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import { useMyAccess } from "../lib/my-permissions";
import {
  countPending,
  flattenRules,
  inputToValue,
  isPending,
  loadPlanRules,
  savePlanRules,
  sectionLabels,
  setAtPath,
  unitHint,
  validatePlanRules,
  valueToInput,
  type JsonObject,
  type PlanRulesRecord,
  type RuleField,
} from "../lib/plan-rules";

/**
 * Regras do plano (planRules) da empresa de planos (frente J3). Mostra o que
 * está gravado em plan_billing_rules e destaca os campos pendentes do cliente.
 * Só o administrador (admin.full) edita; o banco confere de novo e recusa
 * multa acima de 2%.
 */
export function PlanRulesPage() {
  if (env.useMocks) {
    return (
      <Card title="Regras do plano">
        <EmptyState
          title="Disponível com o banco conectado"
          description="Na demonstração as regras do plano não são lidas nem gravadas."
        />
      </Card>
    );
  }
  return <ConnectedPlanRules />;
}

function ConnectedPlanRules() {
  const { tenant } = useTenantRuntime();
  const { user } = useAuth();
  const access = useMyAccess(tenant.slug, user?.id);
  const organizationId = access.data?.organizationId ?? "";
  const canEdit = access.data?.permissions.has("admin.full") === true;
  const query = useQuery({
    queryKey: ["plan-rules", organizationId],
    queryFn: () => loadPlanRules(organizationId),
    enabled: Boolean(organizationId),
  });

  if (access.isLoading || query.isLoading) return <QueryLoading label="Carregando regras…" />;
  if (access.error) return <QueryError error={access.error} />;
  if (query.error) return <QueryError error={query.error} />;
  if (!query.data) {
    return (
      <Card title="Regras do plano">
        <EmptyState
          title="Regras ainda não gravadas"
          description="Sem regras gravadas, cada campo vale como pendente do cliente e o sistema usa o padrão seguro."
        />
      </Card>
    );
  }
  return (
    <PlanRulesEditor
      key={query.data.revision}
      record={query.data}
      organizationId={organizationId}
      canEdit={canEdit}
    />
  );
}

function fieldKey(field: RuleField): string {
  return field.path.join(".");
}

function PlanRulesEditor({
  record,
  organizationId,
  canEdit,
}: {
  record: PlanRulesRecord;
  organizationId: string;
  canEdit: boolean;
}) {
  const queryClient = useQueryClient();
  const [editing, setEditing] = useState(false);
  const [onlyPending, setOnlyPending] = useState(false);
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [applyLateTerms, setApplyLateTerms] = useState(false);
  const [errors, setErrors] = useState<string[]>([]);
  const [notice, setNotice] = useState("");
  const [saving, setSaving] = useState(false);

  const fields = useMemo(() => flattenRules(record.rules), [record.rules]);
  const pendingCount = countPending(record.rules);
  const sections = useMemo(() => {
    const grouped = new Map<string, RuleField[]>();
    for (const field of fields) {
      const section = field.path[0] ?? "";
      if (onlyPending && !isPending(field.value)) continue;
      grouped.set(section, [...(grouped.get(section) ?? []), field]);
    }
    return [...grouped.entries()];
  }, [fields, onlyPending]);

  function buildRules(): JsonObject {
    let rules = record.rules;
    for (const field of fields) {
      const draft = drafts[fieldKey(field)];
      if (draft === undefined || draft === valueToInput(field.value)) continue;
      rules = setAtPath(rules, field.path, inputToValue(draft));
    }
    return rules;
  }

  async function save() {
    setNotice("");
    const rules = buildRules();
    const found = validatePlanRules(rules);
    setErrors(found);
    if (found.length > 0) return;
    setSaving(true);
    try {
      const result = await savePlanRules({
        organizationId,
        rules,
        applyLateTermsToPendingAgreements: applyLateTerms,
      });
      setNotice(
        `Regras salvas (revisão ${result.revision}).` +
          (applyLateTerms ? ` ${result.agreementsSynced} contrato(s) atualizados.` : ""),
      );
      setEditing(false);
      setDrafts({});
      await queryClient.invalidateQueries({ queryKey: ["plan-rules", organizationId] });
    } catch (failure) {
      setErrors([failure instanceof Error ? failure.message : "Não foi possível salvar."]);
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="page-stack">
      <Card
        title="Regras do plano"
        description={`Revisão ${record.revision}${
          record.updatedAt
            ? `, atualizada em ${new Date(record.updatedAt).toLocaleDateString("pt-BR")}`
            : ""
        }. Campo pendente do cliente usa o padrão seguro até receber o valor.`}
        action={
          pendingCount > 0 ? (
            <Badge tone="warning">{pendingCount} campos pendentes do cliente</Badge>
          ) : (
            <Badge tone="success">Nenhum campo pendente</Badge>
          )
        }
      >
        <label className="checkbox-row">
          <input
            type="checkbox"
            checked={onlyPending}
            onChange={(event) => setOnlyPending(event.target.checked)}
          />
          <span>Mostrar só os pendentes do cliente</span>
        </label>
        {!canEdit && <p className="muted">Só o administrador da empresa altera estas regras.</p>}
        {canEdit && !editing && (
          <div className="card-actions">
            <Button
              onClick={() => {
                setNotice("");
                setEditing(true);
              }}
            >
              <Pencil size={15} /> Editar regras
            </Button>
          </div>
        )}
        {notice && (
          <p className="form-status" role="status">
            {notice}
          </p>
        )}
      </Card>

      {sections.map(([section, sectionFields]) => (
        <Card key={section} title={sectionLabels[section] ?? section}>
          <div className="table-scroll">
            <table className="data-table">
              <thead>
                <tr>
                  <th>Campo</th>
                  <th>Valor</th>
                </tr>
              </thead>
              <tbody>
                {sectionFields.map((field) => {
                  const key = fieldKey(field);
                  const pending = isPending(field.value);
                  const hint = unitHint(field.path[field.path.length - 1] ?? "");
                  return (
                    <tr key={key} data-pending={pending ? "true" : undefined}>
                      <td>
                        <code>{field.path.slice(1).join(" › ")}</code>
                        {hint && <small className="muted"> {hint}</small>}
                      </td>
                      <td>
                        {editing ? (
                          <input
                            aria-label={key}
                            value={drafts[key] ?? valueToInput(field.value)}
                            onChange={(event) =>
                              setDrafts((current) => ({ ...current, [key]: event.target.value }))
                            }
                          />
                        ) : pending ? (
                          <Badge tone="warning">Pendente do cliente</Badge>
                        ) : (
                          <span>{valueToInput(field.value)}</span>
                        )}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </Card>
      ))}

      {editing && (
        <Card title="Salvar regras">
          <p className="muted">
            Para deixar um campo pendente, escreva PENDENTE_CLIENTE. Números sem ponto de milhar;
            listas no formato [5, 10, 15].
          </p>
          <label className="checkbox-row">
            <input
              type="checkbox"
              checked={applyLateTerms}
              onChange={(event) => setApplyLateTerms(event.target.checked)}
            />
            <span>
              Aplicar multa, juros e tolerância aos contratos que nasceram sem essas regras
            </span>
          </label>
          {errors.length > 0 && (
            <ul className="field-error" role="alert">
              {errors.map((error) => (
                <li key={error}>{error}</li>
              ))}
            </ul>
          )}
          <div className="card-actions">
            <Button
              variant="secondary"
              disabled={saving}
              onClick={() => {
                setEditing(false);
                setDrafts({});
                setErrors([]);
              }}
            >
              Cancelar
            </Button>
            <Button disabled={saving} onClick={() => void save()}>
              {saving ? "Salvando…" : "Salvar regras"}
            </Button>
          </div>
        </Card>
      )}
    </div>
  );
}
