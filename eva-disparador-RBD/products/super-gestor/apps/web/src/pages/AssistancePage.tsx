import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ClipboardPlus, FileUp, Search, ShieldAlert } from "lucide-react";
import { useEffect, useState, type FormEvent } from "react";
import { toast } from "sonner";
import { DataTable, type Column } from "../components/DataTable";
import { QueryError, QueryLoading } from "../components/QueryState";
import { Badge, Button, Card, EmptyState, Field } from "../components/ui";
import { useTenantRuntime } from "../config/TenantRuntime";
import { subscribeDemoReset } from "../lib/demo-session";
import { env } from "../lib/env";
import {
  CAUSE_OF_DEATH_MESSAGE,
  assistanceStatusLabels,
  authorizeException,
  buildOpenRequestInput,
  canRecheck,
  checkEligibility,
  closeAssistanceRequest,
  documentLink,
  documentTypeLabels,
  eligibilityLabels,
  emptyOpenRequestForm,
  isClosed,
  loadAssistanceContext,
  loadAssistanceRequest,
  loadAssistanceRequests,
  locationTypeLabels,
  mentionsCauseOfDeath,
  newAssistanceKey,
  openAssistanceRequest,
  providerTypeLabels,
  registerProvider,
  resetDemoAssistance,
  searchBeneficiaries,
  stepStatusLabels,
  stepsEditable,
  subscriptionStatusLabels,
  updateStep,
  uploadAssistanceDocument,
  validateOpenRequest,
  type AssistanceContext,
  type AssistanceListItem,
  type AssistanceStep,
  type BeneficiaryOption,
  type DocumentType,
  type LocationType,
  type OpenRequestErrors,
  type OpenRequestForm,
  type ProviderType,
  type StepStatus,
} from "../lib/funeral-assistance";
import { FlowOverviewPage } from "./FlowOverviewPage";

export function AssistancePage({ funeralOnly = false }: { funeralOnly?: boolean }) {
  const { tenant } = useTenantRuntime();
  if (!funeralOnly && tenant.product.commercialProductCode === "EVA_FLOW")
    return <FlowOverviewPage />;
  return <FuneralAssistanceWorkspace tenantSlug={tenant.slug} />;
}

function formatDateTime(value: string | null): string {
  if (!value) return "—";
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "—"
    : date.toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });
}

function formatDay(value: string | null): string {
  if (!value) return "—";
  const date = new Date(`${value.slice(0, 10)}T12:00:00Z`);
  return Number.isNaN(date.getTime()) ? "—" : date.toLocaleDateString("pt-BR", { timeZone: "UTC" });
}

function errorText(error: unknown, fallback: string): string {
  return error instanceof Error && error.message ? error.message : fallback;
}

/** Acionamento do benefício: abrir, conferir o direito, operar e encerrar. */
function FuneralAssistanceWorkspace({ tenantSlug }: { tenantSlug: string }) {
  const queryClient = useQueryClient();
  const [opening, setOpening] = useState(false);
  const [selectedId, setSelectedId] = useState<string>();

  const contextQuery = useQuery({
    queryKey: ["assistance", "context", tenantSlug],
    queryFn: () => loadAssistanceContext(tenantSlug),
  });
  const context = contextQuery.data;
  const listQuery = useQuery({
    queryKey: ["assistance", "list", context?.organizationId ?? ""],
    queryFn: () => loadAssistanceRequests(context?.organizationId ?? ""),
    enabled: Boolean(context?.canRead),
  });

  useEffect(
    () =>
      subscribeDemoReset(() => {
        resetDemoAssistance();
        setOpening(false);
        setSelectedId(undefined);
        void queryClient.invalidateQueries({ queryKey: ["assistance"] });
      }),
    [queryClient],
  );

  if (contextQuery.isLoading) return <QueryLoading label="Conferindo permissão…" />;
  if (contextQuery.error) return <QueryError error={contextQuery.error} />;
  if (!context?.canRead) {
    return (
      <div className="page-stack">
        <Card title="Acionamento do benefício">
          <EmptyState
            title="Acesso restrito"
            description="Os dados de óbito só aparecem para quem tem permissão de assistência. Peça o acesso ao administrador da empresa."
          />
        </Card>
      </div>
    );
  }

  const pendingSteps = context.steps.some((step) => step.pendingClient);
  const rows = listQuery.data ?? [];
  const columns: Column<AssistanceListItem>[] = [
    { key: "number", header: "Número", render: (row) => <strong>{row.number}</strong> },
    { key: "person", header: "Falecido", render: (row) => row.personName },
    { key: "event", header: "Óbito", render: (row) => formatDateTime(row.eventDate) },
    { key: "benefits", header: "Benefícios", render: (row) => row.benefits.join(", ") || "—" },
    {
      key: "status",
      header: "Situação",
      render: (row) => (
        <Badge tone={assistanceStatusLabels[row.status].tone}>
          {assistanceStatusLabels[row.status].label}
        </Badge>
      ),
    },
    {
      key: "eligibility",
      header: "Direito",
      render: (row) => (
        <Badge tone={eligibilityLabels[row.eligibilityStatus].tone}>
          {eligibilityLabels[row.eligibilityStatus].label}
        </Badge>
      ),
    },
    {
      key: "actions",
      header: "",
      render: (row) => (
        <Button variant="secondary" onClick={() => setSelectedId(row.id)}>
          Ver atendimento
        </Button>
      ),
    },
  ];

  return (
    <div className="page-stack">
      <Card
        title="Acionamento do benefício"
        description="Atendimento quando ocorre um óbito: confere o direito do beneficiário e registra etapas, prestadores e documentos."
        action={
          context.canWrite ? (
            <Button onClick={() => setOpening((value) => !value)}>
              <ClipboardPlus size={16} /> {opening ? "Fechar formulário" : "Abrir solicitação"}
            </Button>
          ) : undefined
        }
      >
        {env.useMocks && (
          <p className="form-status" role="note">
            Demonstração: dados fictícios, nada é gravado.
          </p>
        )}
        {(pendingSteps || context.tolerancePendingClient) && (
          <div className="inline-notice" role="note">
            <ShieldAlert size={18} />
            <div>
              <strong>Regras provisórias</strong>
              {pendingSteps && (
                <span>
                  As etapas do atendimento são provisórias. O procedimento real ainda vai ser
                  enviado pelo cliente.
                </span>
              )}
              {context.tolerancePendingClient && (
                <span>
                  Tolerância de atraso de pagamento pendente do cliente: qualquer fatura vencida
                  antes do óbito nega o direito, e quem tem permissão pode autorizar a exceção.
                </span>
              )}
            </div>
          </div>
        )}
        {opening && context.canWrite && (
          <OpenRequestPanel
            context={context}
            onOpened={(id) => {
              setOpening(false);
              setSelectedId(id);
              void queryClient.invalidateQueries({ queryKey: ["assistance", "list"] });
            }}
          />
        )}
        {listQuery.isLoading ? (
          <QueryLoading label="Carregando atendimentos…" />
        ) : listQuery.error ? (
          <QueryError error={listQuery.error} />
        ) : rows.length === 0 ? (
          <EmptyState
            title="Nenhum atendimento aberto"
            description="Quando houver um óbito, use “Abrir solicitação” para registrar o chamado e conferir o direito."
          />
        ) : (
          <DataTable rows={rows} columns={columns} getKey={(row) => row.id} />
        )}
      </Card>
      {selectedId && (
        <RequestDetailPanel
          key={selectedId}
          requestId={selectedId}
          context={context}
          onClose={() => setSelectedId(undefined)}
        />
      )}
    </div>
  );
}

// ---------------------------------------------------------------------------
// Abertura
// ---------------------------------------------------------------------------

function OpenRequestPanel({
  context,
  onOpened,
}: {
  context: AssistanceContext;
  onOpened: (id: string) => void;
}) {
  const [form, setForm] = useState<OpenRequestForm>(emptyOpenRequestForm);
  const [errors, setErrors] = useState<OpenRequestErrors>({});
  const [search, setSearch] = useState("");
  const [results, setResults] = useState<BeneficiaryOption[]>();
  const [idempotencyKey] = useState(newAssistanceKey);

  const searchMutation = useMutation({
    mutationFn: () => searchBeneficiaries(context.organizationId, search),
    onSuccess: (found) => setResults(found),
    onError: (error) => toast.error(errorText(error, "Não foi possível buscar.")),
  });

  const openMutation = useMutation({
    mutationFn: () =>
      openAssistanceRequest(buildOpenRequestInput(context.organizationId, form, idempotencyKey)),
    onSuccess: (result) => {
      toast.success(
        result.status === "DENIED"
          ? "Atendimento aberto. O direito foi negado: veja o motivo no atendimento."
          : "Atendimento aberto e direito confirmado.",
      );
      onOpened(result.id);
    },
    onError: (error) => toast.error(errorText(error, "Não foi possível abrir o atendimento.")),
  });

  function update<K extends keyof OpenRequestForm>(field: K, value: OpenRequestForm[K]) {
    setForm((current) => ({ ...current, [field]: value }));
    setErrors((current) => ({ ...current, [field]: undefined }));
  }

  function choose(option: BeneficiaryOption) {
    setForm((current) => ({
      ...current,
      personId: option.personId,
      subscriptionId: option.subscriptionId,
    }));
    setErrors((current) => ({ ...current, personId: undefined }));
  }

  function toggleBenefit(code: string, checked: boolean) {
    update(
      "benefitCodes",
      checked ? [...form.benefitCodes, code] : form.benefitCodes.filter((item) => item !== code),
    );
  }

  function submit(event: FormEvent) {
    event.preventDefault();
    const found = validateOpenRequest(form);
    setErrors(found);
    if (Object.keys(found).length > 0) return;
    openMutation.mutate();
  }

  return (
    <form className="draft-panel" onSubmit={submit} aria-label="Abrir solicitação">
      <strong>Falecido</strong>
      <div className="form-grid">
        <Field
          label="Buscar beneficiário (nome ou 4 últimos dígitos do CPF)"
          error={errors.personId}
        >
          <input
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            onKeyDown={(event) => {
              if (event.key === "Enter") {
                event.preventDefault();
                searchMutation.mutate();
              }
            }}
          />
        </Field>
        <div className="card-actions">
          <Button
            type="button"
            variant="secondary"
            disabled={searchMutation.isPending}
            onClick={() => searchMutation.mutate()}
          >
            <Search size={16} /> Buscar
          </Button>
        </div>
      </div>
      {results && results.length === 0 && (
        <p className="form-status">Nenhum beneficiário de plano funeral com esse nome.</p>
      )}
      {results && results.length > 0 && (
        <div className="quote-lines" role="radiogroup" aria-label="Beneficiários encontrados">
          {results.map((option) => (
            <label key={`${option.personId}-${option.subscriptionId}`} className="checkbox-row">
              <input
                type="radio"
                name="assistance-person"
                checked={
                  form.personId === option.personId && form.subscriptionId === option.subscriptionId
                }
                disabled={option.hasOpenRequest}
                onChange={() => choose(option)}
              />
              <span>
                <strong>{option.fullName}</strong>
                {option.cpfLast4 && <> · CPF final {option.cpfLast4}</>}
                {option.contractNumber && <> · Contrato {option.contractNumber}</>}
                {" · Plano "}
                {subscriptionStatusLabels[option.subscriptionStatus] ?? option.subscriptionStatus}
                {option.hasOpenRequest && <> · já tem atendimento</>}
              </span>
            </label>
          ))}
        </div>
      )}

      <strong>Chamado</strong>
      <div className="form-grid">
        <Field label="Quem chamou" error={errors.callerName}>
          <input
            value={form.callerName}
            onChange={(event) => update("callerName", event.target.value)}
          />
        </Field>
        <Field label="Telefone de quem chamou" error={errors.callerPhone}>
          <input
            inputMode="tel"
            value={form.callerPhone}
            onChange={(event) => update("callerPhone", event.target.value)}
          />
        </Field>
        <Field label="Parentesco" error={errors.callerRelationship}>
          <input
            value={form.callerRelationship}
            onChange={(event) => update("callerRelationship", event.target.value)}
          />
        </Field>
        <Field label="Data e hora do óbito" error={errors.eventDate}>
          <input
            type="datetime-local"
            value={form.eventDate}
            onChange={(event) => update("eventDate", event.target.value)}
          />
        </Field>
        <Field label="Onde a pessoa está" error={errors.eventLocation}>
          <input
            value={form.eventLocation}
            onChange={(event) => update("eventLocation", event.target.value)}
          />
        </Field>
        <Field label="Cidade" error={errors.eventCity}>
          <input
            value={form.eventCity}
            onChange={(event) => update("eventCity", event.target.value)}
          />
        </Field>
        <Field label="Tipo de local">
          <select
            value={form.locationType}
            onChange={(event) => update("locationType", event.target.value as LocationType | "")}
          >
            <option value="">Não informado</option>
            {(Object.keys(locationTypeLabels) as LocationType[]).map((code) => (
              <option key={code} value={code}>
                {locationTypeLabels[code]}
              </option>
            ))}
          </select>
        </Field>
      </div>

      <strong>Benefícios pedidos</strong>
      <div className="checkbox-row" role="group" aria-label="Benefícios pedidos">
        {context.benefits.map((benefit) => (
          <label key={benefit.code}>
            <input
              type="checkbox"
              checked={form.benefitCodes.includes(benefit.code)}
              onChange={(event) => toggleBenefit(benefit.code, event.target.checked)}
            />
            {benefit.name}
          </label>
        ))}
      </div>
      {errors.benefitCodes && <span className="field-error">{errors.benefitCodes}</span>}

      <Field
        label="Observações"
        hint="Não registre a causa da morte. O sistema não guarda essa informação."
        error={errors.notes}
      >
        <textarea
          rows={3}
          value={form.notes}
          onChange={(event) => update("notes", event.target.value)}
        />
      </Field>
      <div className="card-actions">
        <Button type="submit" disabled={openMutation.isPending}>
          {openMutation.isPending ? "Abrindo…" : "Abrir e conferir o direito"}
        </Button>
      </div>
    </form>
  );
}

// ---------------------------------------------------------------------------
// Detalhe
// ---------------------------------------------------------------------------

function RequestDetailPanel({
  requestId,
  context,
  onClose,
}: {
  requestId: string;
  context: AssistanceContext;
  onClose: () => void;
}) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ["assistance", "detail", requestId],
    queryFn: () => loadAssistanceRequest(requestId),
  });
  const [justification, setJustification] = useState("");
  const [closeOutcome, setCloseOutcome] = useState<"COMPLETED" | "CANCELLED">("COMPLETED");
  const [closeReason, setCloseReason] = useState("");

  function refresh() {
    void queryClient.invalidateQueries({ queryKey: ["assistance"] });
  }

  const action = useMutation({
    mutationFn: (run: () => Promise<void>) => run(),
    onSuccess: refresh,
    onError: (error) => toast.error(errorText(error, "Não foi possível concluir a operação.")),
  });

  if (query.isLoading) return <QueryLoading label="Abrindo atendimento…" />;
  if (query.error) return <QueryError error={query.error} />;
  const detail = query.data;
  if (!detail) return null;
  const closed = isClosed(detail.status);
  const busy = action.isPending;

  return (
    <Card
      title={`Atendimento ${detail.number}`}
      description={`${detail.person.fullName} · aberto em ${formatDateTime(detail.openedAt)}${
        detail.openedByName ? ` por ${detail.openedByName}` : ""
      }`}
      action={
        <Button variant="secondary" onClick={onClose}>
          Fechar
        </Button>
      }
    >
      <div className="checkbox-row">
        <Badge tone={assistanceStatusLabels[detail.status].tone}>
          {assistanceStatusLabels[detail.status].label}
        </Badge>
        <Badge tone={eligibilityLabels[detail.eligibilityStatus].tone}>
          {eligibilityLabels[detail.eligibilityStatus].label}
        </Badge>
      </div>
      <dl className="quote-lines">
        <div>
          <dt className="muted-text">Óbito</dt>
          <dd>
            {formatDateTime(detail.eventDate)} · {detail.eventLocation ?? "—"}
            {detail.eventCity ? `, ${detail.eventCity}` : ""}
            {detail.locationType ? ` (${locationTypeLabels[detail.locationType]})` : ""}
          </dd>
        </div>
        <div>
          <dt className="muted-text">Quem chamou</dt>
          <dd>
            {detail.caller.name}
            {detail.caller.relationship ? ` · ${detail.caller.relationship}` : ""}
            {detail.caller.phone ? ` · ${detail.caller.phone}` : ""}
          </dd>
        </div>
        <div>
          <dt className="muted-text">Plano</dt>
          <dd>
            {detail.subscription.contractNumber
              ? `Contrato ${detail.subscription.contractNumber} · `
              : ""}
            {subscriptionStatusLabels[detail.subscription.status] ?? detail.subscription.status}
          </dd>
        </div>
        {detail.notes && (
          <div>
            <dt className="muted-text">Observações</dt>
            <dd>{detail.notes}</dd>
          </div>
        )}
      </dl>

      <h3>Direito</h3>
      <p className="form-status">
        Conferido na data do óbito ({formatDay(detail.referenceDate)}): plano ativo, beneficiário no
        plano, carência de cada benefício e faturas em atraso.
      </p>
      <DataTable
        rows={detail.benefits}
        getKey={(row) => row.id}
        columns={[
          {
            key: "benefit",
            header: "Benefício",
            render: (row) => <strong>{row.benefitName}</strong>,
          },
          {
            key: "status",
            header: "Direito",
            render: (row) => (
              <Badge tone={eligibilityLabels[row.status].tone}>
                {eligibilityLabels[row.status].label}
              </Badge>
            ),
          },
          {
            key: "reason",
            header: "Motivo",
            render: (row) => (
              <div>
                {row.denialReason ?? "—"}
                {row.exceptionAuthorizedAt && (
                  <div className="muted-text">
                    Exceção autorizada por {row.exceptionAuthorizedByName ?? "—"} em{" "}
                    {formatDateTime(row.exceptionAuthorizedAt)}: {row.exceptionJustification}
                  </div>
                )}
              </div>
            ),
          },
        ]}
      />
      {context.canWrite && canRecheck(detail.status) && (
        <div className="card-actions">
          <Button
            variant="secondary"
            disabled={busy}
            onClick={() => action.mutate(() => checkEligibility(detail.id))}
          >
            Conferir o direito de novo
          </Button>
        </div>
      )}
      {detail.status === "DENIED" && context.canAuthorizeException && (
        <div className="draft-panel">
          <strong>Autorizar exceção</strong>
          <Field
            label="Justificativa (fica registrada com o seu nome)"
            hint="Ao menos 10 caracteres. Não registre a causa da morte."
          >
            <textarea
              rows={2}
              value={justification}
              onChange={(event) => setJustification(event.target.value)}
            />
          </Field>
          <div className="card-actions">
            <Button
              disabled={busy || justification.trim().length < 10}
              onClick={() => {
                if (mentionsCauseOfDeath(justification)) {
                  toast.error(CAUSE_OF_DEATH_MESSAGE);
                  return;
                }
                action.mutate(async () => {
                  await authorizeException(detail.id, justification);
                  setJustification("");
                  toast.success("Exceção autorizada e registrada.");
                });
              }}
            >
              Autorizar exceção
            </Button>
          </div>
        </div>
      )}
      {detail.status === "DENIED" && !context.canAuthorizeException && (
        <p className="form-status">
          Direito negado. Só quem tem permissão de exceção pode liberar este atendimento.
        </p>
      )}

      <h3>Etapas</h3>
      {context.steps.some((step) => step.pendingClient) && (
        <p className="form-status">Etapas provisórias: o procedimento real virá do cliente.</p>
      )}
      <div className="quote-lines">
        {detail.steps.map((step) => (
          <StepRow
            key={`${step.id}-${step.status}`}
            step={step}
            context={context}
            editable={context.canWrite && stepsEditable(detail.status)}
            busy={busy}
            onSave={(status, providerId, notes) =>
              action.mutate(() =>
                updateStep({ requestId: detail.id, stepId: step.id, status, providerId, notes }),
              )
            }
          />
        ))}
      </div>
      {context.canWrite && !closed && <ProviderForm context={context} onSaved={refresh} />}

      <h3>Documentos</h3>
      {detail.documents.length === 0 ? (
        <p className="form-status">Nenhum documento anexado.</p>
      ) : (
        <ul>
          {detail.documents.map((document) => (
            <li key={document.id}>
              <strong>{documentTypeLabels[document.documentType]}</strong> · {document.fileName} ·{" "}
              {formatDateTime(document.uploadedAt)}
              {!env.useMocks && (
                <>
                  {" "}
                  <Button
                    variant="secondary"
                    onClick={() => {
                      documentLink(document.objectPath)
                        .then((url) => window.open(url, "_blank", "noopener"))
                        .catch((error: unknown) =>
                          toast.error(errorText(error, "Não foi possível abrir o arquivo.")),
                        );
                    }}
                  >
                    Ver
                  </Button>
                </>
              )}
            </li>
          ))}
        </ul>
      )}
      {context.canWrite && !closed && (
        <DocumentUpload
          busy={busy}
          onUpload={(documentType, file, notes) =>
            action.mutate(() =>
              uploadAssistanceDocument({
                organizationId: detail.organizationId || context.organizationId,
                requestId: detail.id,
                documentType,
                file,
                notes,
              }),
            )
          }
        />
      )}

      <h3>Encerramento</h3>
      {closed ? (
        <p className="form-status">
          {assistanceStatusLabels[detail.status].label} em {formatDateTime(detail.closedAt)}
          {detail.closedByName ? ` por ${detail.closedByName}` : ""}
          {detail.closureReason ? `: ${detail.closureReason}` : "."}
        </p>
      ) : context.canWrite ? (
        <div className="form-grid">
          <Field label="Como encerrar">
            <select
              value={closeOutcome}
              onChange={(event) => setCloseOutcome(event.target.value as "COMPLETED" | "CANCELLED")}
            >
              <option value="COMPLETED">Concluído</option>
              <option value="CANCELLED">Cancelado</option>
            </select>
          </Field>
          <Field label="Motivo ou resumo" hint="Obrigatório para cancelar.">
            <input value={closeReason} onChange={(event) => setCloseReason(event.target.value)} />
          </Field>
          <div className="card-actions">
            <Button
              variant="secondary"
              disabled={busy}
              onClick={() =>
                action.mutate(async () => {
                  await closeAssistanceRequest(detail.id, closeOutcome, closeReason);
                  toast.success("Atendimento encerrado.");
                })
              }
            >
              Encerrar atendimento
            </Button>
          </div>
        </div>
      ) : null}
    </Card>
  );
}

function StepRow({
  step,
  context,
  editable,
  busy,
  onSave,
}: {
  step: AssistanceStep;
  context: AssistanceContext;
  editable: boolean;
  busy: boolean;
  onSave: (status: StepStatus, providerId: string | null, notes: string) => void;
}) {
  const [status, setStatus] = useState<StepStatus>(step.status);
  const [providerId, setProviderId] = useState(step.providerId ?? "");
  const [notes, setNotes] = useState(step.notes ?? "");

  if (!editable) {
    return (
      <div>
        <strong>
          {step.position}. {step.name}
        </strong>
        {!step.required && <span className="muted-text"> (opcional)</span>} ·{" "}
        {stepStatusLabels[step.status]}
        {step.providerName && <> · {step.providerName}</>}
        {step.notes && <div className="muted-text">{step.notes}</div>}
      </div>
    );
  }

  return (
    <div className="form-grid" role="group" aria-label={`Etapa ${step.name}`}>
      <Field label={`${step.position}. ${step.name}${step.required ? "" : " (opcional)"}`}>
        <select value={status} onChange={(event) => setStatus(event.target.value as StepStatus)}>
          {(Object.keys(stepStatusLabels) as StepStatus[]).map((code) => (
            <option key={code} value={code}>
              {stepStatusLabels[code]}
            </option>
          ))}
        </select>
      </Field>
      <Field label="Prestador">
        <select value={providerId} onChange={(event) => setProviderId(event.target.value)}>
          <option value="">Nenhum</option>
          {context.providers.map((provider) => (
            <option key={provider.id} value={provider.id}>
              {provider.name} ({providerTypeLabels[provider.providerType]})
            </option>
          ))}
        </select>
      </Field>
      <Field
        label="Observação"
        hint={step.required ? "Obrigatória para pular a etapa." : undefined}
      >
        <input value={notes} onChange={(event) => setNotes(event.target.value)} />
      </Field>
      <div className="card-actions">
        <Button
          variant="secondary"
          disabled={busy}
          onClick={() => {
            if (mentionsCauseOfDeath(notes)) {
              toast.error(CAUSE_OF_DEATH_MESSAGE);
              return;
            }
            onSave(status, providerId || null, notes);
          }}
        >
          Salvar etapa
        </Button>
      </div>
    </div>
  );
}

function ProviderForm({ context, onSaved }: { context: AssistanceContext; onSaved: () => void }) {
  const [name, setName] = useState("");
  const [providerType, setProviderType] = useState<ProviderType>("FUNERARIA");
  const [phone, setPhone] = useState("");
  const [city, setCity] = useState("");
  const mutation = useMutation({
    mutationFn: () => registerProvider(context.organizationId, { name, providerType, phone, city }),
    onSuccess: (provider) => {
      toast.success(`Prestador ${provider.name} disponível nas etapas.`);
      setName("");
      setPhone("");
      setCity("");
      onSaved();
    },
    onError: (error) => toast.error(errorText(error, "Não foi possível cadastrar o prestador.")),
  });

  return (
    <details>
      <summary>Cadastrar prestador</summary>
      <div className="form-grid">
        <Field label="Nome do prestador">
          <input value={name} onChange={(event) => setName(event.target.value)} />
        </Field>
        <Field label="Tipo">
          <select
            value={providerType}
            onChange={(event) => setProviderType(event.target.value as ProviderType)}
          >
            {(Object.keys(providerTypeLabels) as ProviderType[]).map((code) => (
              <option key={code} value={code}>
                {providerTypeLabels[code]}
              </option>
            ))}
          </select>
        </Field>
        <Field label="Telefone">
          <input inputMode="tel" value={phone} onChange={(event) => setPhone(event.target.value)} />
        </Field>
        <Field label="Cidade">
          <input value={city} onChange={(event) => setCity(event.target.value)} />
        </Field>
        <div className="card-actions">
          <Button
            variant="secondary"
            disabled={mutation.isPending || name.trim().length < 2}
            onClick={() => mutation.mutate()}
          >
            Cadastrar prestador
          </Button>
        </div>
      </div>
    </details>
  );
}

function DocumentUpload({
  busy,
  onUpload,
}: {
  busy: boolean;
  onUpload: (documentType: DocumentType, file: File, notes: string) => void;
}) {
  const [documentType, setDocumentType] = useState<DocumentType>("CERTIDAO_OBITO");
  const [file, setFile] = useState<File | null>(null);
  const [notes, setNotes] = useState("");

  return (
    <div className="form-grid">
      <Field label="Tipo de documento">
        <select
          value={documentType}
          onChange={(event) => setDocumentType(event.target.value as DocumentType)}
        >
          {(Object.keys(documentTypeLabels) as DocumentType[]).map((code) => (
            <option key={code} value={code}>
              {documentTypeLabels[code]}
            </option>
          ))}
        </select>
      </Field>
      <Field label="Arquivo (PDF, JPG ou PNG, até 10 MB)">
        <input
          type="file"
          accept="application/pdf,image/jpeg,image/png"
          onChange={(event) => setFile(event.target.files?.[0] ?? null)}
        />
      </Field>
      <Field
        label="Observação do documento"
        hint="O arquivo é só guardado; o sistema não lê nem registra o conteúdo."
      >
        <input value={notes} onChange={(event) => setNotes(event.target.value)} />
      </Field>
      <div className="card-actions">
        <Button
          variant="secondary"
          disabled={busy || !file}
          onClick={() => {
            if (file) onUpload(documentType, file, notes);
          }}
        >
          <FileUp size={16} /> Anexar documento
        </Button>
      </div>
    </div>
  );
}
