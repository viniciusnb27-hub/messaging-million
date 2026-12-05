import { useEffect, useMemo, useState, type FormEvent } from "react";
import { toast } from "sonner";
import {
  COLLECTION_CADENCE_KINDS,
  COLLECTION_CHANNELS,
  COLLECTION_STEP_ACTIONS,
  COLLECTION_TEMPLATES,
  COLLECTION_TEMPLATE_CODES,
  DEFAULT_COLLECTION_SETTINGS,
  DEFAULT_COLLECTION_STEPS,
  collectionMessageValues,
  collectionStepCode,
  planCollectionMessageValues,
  renderCollectionTemplate,
  validateCollectionCadence,
  type CollectionCadenceKind,
  type CollectionCadenceStep,
  type CollectionChannel,
  type CollectionStepAction,
  type CollectionTemplateCode,
  type PlanCollectionCadence,
  type PlanCollectionStep,
} from "@yatta/domain";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { tenantHasVehicles } from "../../lib/vehicle-content-guard";
import { Button, Card, EmptyState, Skeleton } from "../ui";
import {
  channelLabels,
  collectionCadenceTexts,
  offsetLabel,
  planCadenceTexts,
  planTemplateLabels,
  stepActionLabels,
  type CollectionCadenceConfig,
  type CollectionCadenceTexts,
} from "./collection-cadence-api";
import { useCollectionCadence, useSaveCollectionCadence } from "./use-collection-cadence";
import "./collection.css";

export const COLLECTION_CADENCE_ANCHOR = "regua-de-cobranca";

const timezones = [
  "America/Sao_Paulo",
  "America/Bahia",
  "America/Fortaleza",
  "America/Recife",
  "America/Belem",
  "America/Manaus",
  "America/Cuiaba",
  "America/Campo_Grande",
  "America/Porto_Velho",
  "America/Boa_Vista",
  "America/Rio_Branco",
  "America/Noronha",
];

const hours = Array.from({ length: 25 }, (_, hour) => hour);

function defaultTemplateFor(
  kind: CollectionCadenceKind,
  offsetDays: number,
): CollectionTemplateCode {
  if (kind === "WEEKLY_RENTAL") {
    return offsetDays < 0 ? "COLLECTION_RENTAL_REMINDER" : "COLLECTION_RENTAL_DUE_TODAY";
  }
  if (offsetDays < 0) return "COLLECTION_REMINDER_BEFORE_DUE";
  if (offsetDays === 0) return "COLLECTION_DUE_TODAY";
  return offsetDays >= 7 ? "COLLECTION_OVERDUE_FOLLOW_UP" : "COLLECTION_OVERDUE_FIRST";
}

function cloneDefaults(): CollectionCadenceStep[] {
  return DEFAULT_COLLECTION_STEPS.map((step) => ({ ...step, channels: [...step.channels] }));
}

function previewText(
  step: CollectionCadenceStep,
  portalBaseUrl: string | null,
  organizationName: string,
): string {
  if (step.action === "MANUAL_REVIEW") {
    return "Sem mensagem ao cliente: abre pendência de revisão manual e tarefa urgente para a equipe.";
  }
  const code = step.templateCode as CollectionTemplateCode | null;
  const template = code && code in COLLECTION_TEMPLATES ? COLLECTION_TEMPLATES[code] : null;
  if (!template) return "Mensagem personalizada do parceiro.";
  const late = Math.max(step.offsetDays, 0);
  const lateFee = late > 0 ? 3_000n : 0n;
  const interest = late > 0 ? BigInt(late) * 50n : 0n;
  const values = collectionMessageValues({
    customerDisplayName: "Maria da Silva",
    organizationName,
    installmentLabel: step.cadenceKind === "WEEKLY_RENTAL" ? "semanal" : "3 de 24",
    dueDate: "2026-11-10",
    daysLate: late,
    originalCents: 150_000n,
    lateFeeCents: lateFee,
    interestCents: interest,
    updatedCents: 150_000n + lateFee + interest,
    portalBaseUrl,
  });
  const channel: CollectionChannel = step.channels.includes("WHATSAPP") ? "WHATSAPP" : "EMAIL";
  return renderCollectionTemplate(
    channel === "WHATSAPP" ? template.whatsapp : template.email,
    values,
  );
}

// ---------------------------------------------------------------------------
// Empresa de planos: passos das mensalidades (planRules, só leitura)
// ---------------------------------------------------------------------------

function planStepTitle(step: PlanCollectionStep): string {
  if (step.action === "MANUAL_REVIEW") return "Revisão manual";
  return (step.templateCode && planTemplateLabels[step.templateCode]) || "Aviso";
}

function planStepStatus(step: PlanCollectionStep): string {
  if (step.enabled) return "Ligado";
  if (step.pending.includes("approvedByOwner")) return "Desligado até o dono aprovar";
  if (step.pending.includes("offsetDays")) return "Desligado: dias pendentes do cliente";
  return "Desligado";
}

function planPreviewText(
  plan: PlanCollectionCadence,
  step: PlanCollectionStep,
  portalBaseUrl: string | null,
  organizationName: string,
): string {
  if (step.action === "MANUAL_REVIEW") {
    return "Sem mensagem à família: abre pendência de revisão manual e tarefa urgente para a equipe.";
  }
  const message = step.templateCode ? plan.messages[step.templateCode] : undefined;
  const channel: CollectionChannel = step.channels.includes("WHATSAPP") ? "WHATSAPP" : "EMAIL";
  const text = channel === "WHATSAPP" ? message?.whatsapp : message?.email;
  if (!text) {
    return "Texto pendente do cliente: a mensagem vem das regras do plano e ainda não foi definida.";
  }
  const late = Math.max(step.offsetDays ?? 0, 0);
  const lateFee = late > 0 ? 300n : 0n;
  const interest = late > 0 ? BigInt(late) * 5n : 0n;
  return renderCollectionTemplate(
    text,
    planCollectionMessageValues({
      customerDisplayName: "Maria da Silva",
      organizationName,
      planName: "Plano funerário",
      dueDate: "2026-11-10",
      daysLate: late,
      originalCents: 15_000n,
      lateFeeCents: lateFee,
      interestCents: interest,
      updatedCents: 15_000n + lateFee + interest,
      portalBaseUrl,
    }),
  );
}

function PlanStepsFieldset({
  plan,
  onPreview,
}: {
  plan: PlanCollectionCadence | null;
  onPreview: (step: PlanCollectionStep) => void;
}) {
  if (!plan) {
    return (
      <fieldset className="collection-fieldset">
        <legend>Mensalidades do plano</legend>
        <p className="muted">Régua das mensalidades indisponível.</p>
      </fieldset>
    );
  }
  return (
    <fieldset className="collection-fieldset">
      <legend>Mensalidades do plano</legend>
      <p className="collection-note collection-note-info">
        {plan.approvedByOwner
          ? "Os dias e os textos vêm das regras do plano. Para mudar, atualize as regras do plano."
          : "Desligada até a aprovação do dono. Os dias e os textos vêm das regras do plano e estão pendentes do cliente."}
      </p>
      {plan.steps.length === 0 ? (
        <p className="muted">Sem passos: nenhuma mensagem para as mensalidades.</p>
      ) : (
        <div className="table-scroll">
          <table className="collection-table">
            <thead>
              <tr>
                <th scope="col">Passo</th>
                <th scope="col">Quando</th>
                <th scope="col">O que faz</th>
                <th scope="col">Canais</th>
                <th scope="col">Situação</th>
                <th scope="col">
                  <span className="sr-only">Ações</span>
                </th>
              </tr>
            </thead>
            <tbody>
              {plan.steps.map((step) => (
                <tr
                  key={step.stepCode}
                  className={step.enabled ? undefined : "collection-step-off"}
                >
                  <td>{planStepTitle(step)}</td>
                  <td>
                    {step.offsetDays === null
                      ? "Dias pendentes do cliente"
                      : offsetLabel(step.offsetDays)}
                  </td>
                  <td>{stepActionLabels[step.action]}</td>
                  <td>
                    {step.action === "MANUAL_REVIEW"
                      ? "Equipe"
                      : step.channels.map((channel) => channelLabels[channel]).join(", ")}
                  </td>
                  <td>{planStepStatus(step)}</td>
                  <td className="collection-row-actions">
                    <Button variant="ghost" size="sm" onClick={() => onPreview(step)}>
                      Ver mensagem
                    </Button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </fieldset>
  );
}

function StepRow({
  step,
  texts,
  onChange,
  onRemove,
  onPreview,
}: {
  step: CollectionCadenceStep;
  texts: CollectionCadenceTexts;
  onChange: (next: CollectionCadenceStep) => void;
  onRemove: () => void;
  onPreview: () => void;
}) {
  const label = `${texts.kinds[step.cadenceKind]}, ${offsetLabel(step.offsetDays)}`;
  const toggleChannel = (channel: CollectionChannel, checked: boolean) =>
    onChange({
      ...step,
      channels: checked
        ? [...new Set([...step.channels, channel])]
        : step.channels.filter((value) => value !== channel),
    });

  return (
    <tr className={step.enabled ? undefined : "collection-step-off"}>
      <td>
        <input
          type="checkbox"
          aria-label={`Ativar passo: ${label}`}
          checked={step.enabled}
          onChange={(event) => onChange({ ...step, enabled: event.target.checked })}
        />
      </td>
      <td>
        <div className="collection-offset">
          <input
            type="number"
            min={-30}
            max={90}
            step={1}
            aria-label={`Dias em relação ao vencimento: ${label}`}
            value={step.offsetDays}
            onChange={(event) => {
              const offsetDays = Number.parseInt(event.target.value, 10);
              if (Number.isNaN(offsetDays)) return;
              onChange({ ...step, offsetDays, stepCode: collectionStepCode(offsetDays) });
            }}
          />
          <span className="muted">{offsetLabel(step.offsetDays)}</span>
        </div>
      </td>
      <td>
        <select
          aria-label={`Ação: ${label}`}
          value={step.action}
          onChange={(event) => {
            const action = event.target.value as CollectionStepAction;
            onChange(
              action === "MANUAL_REVIEW"
                ? { ...step, action, channels: [], templateCode: null }
                : {
                    ...step,
                    action,
                    channels: step.channels.length ? step.channels : [...COLLECTION_CHANNELS],
                    templateCode:
                      step.templateCode ?? defaultTemplateFor(step.cadenceKind, step.offsetDays),
                  },
            );
          }}
        >
          {COLLECTION_STEP_ACTIONS.map((action) => (
            <option key={action} value={action}>
              {stepActionLabels[action]}
            </option>
          ))}
        </select>
      </td>
      <td>
        {step.action === "MANUAL_REVIEW" ? (
          <span className="muted">Equipe</span>
        ) : (
          <div className="collection-channels">
            {COLLECTION_CHANNELS.map((channel) => (
              <label key={channel}>
                <input
                  type="checkbox"
                  checked={step.channels.includes(channel)}
                  onChange={(event) => toggleChannel(channel, event.target.checked)}
                />
                {channelLabels[channel]}
              </label>
            ))}
          </div>
        )}
      </td>
      <td>
        {step.action === "MANUAL_REVIEW" ? (
          <span className="muted">—</span>
        ) : (
          <select
            aria-label={`Mensagem: ${label}`}
            value={step.templateCode ?? ""}
            onChange={(event) => onChange({ ...step, templateCode: event.target.value || null })}
          >
            {step.templateCode && !(step.templateCode in texts.templates) && (
              <option value={step.templateCode}>{step.templateCode}</option>
            )}
            {COLLECTION_TEMPLATE_CODES.map((code) => (
              <option key={code} value={code}>
                {texts.templates[code]}
              </option>
            ))}
          </select>
        )}
      </td>
      <td className="collection-row-actions">
        <Button variant="ghost" size="sm" onClick={onPreview}>
          Ver mensagem
        </Button>
        <Button variant="ghost" size="sm" onClick={onRemove} aria-label={`Remover passo: ${label}`}>
          Remover
        </Button>
      </td>
    </tr>
  );
}

function CadenceForm({
  config,
  texts,
  organizationName,
  planMode,
}: {
  config: CollectionCadenceConfig;
  texts: CollectionCadenceTexts;
  organizationName: string;
  /** Empresa de planos: mostra as mensalidades e grava só o funcionamento. */
  planMode: boolean;
}) {
  const [draft, setDraft] = useState(config);
  const [preview, setPreview] = useState<string>();
  const [error, setError] = useState<string>();
  const mutation = useSaveCollectionCadence({ includeSteps: !planMode });

  useEffect(() => setDraft(config), [config]);

  const errors = useMemo(
    () => validateCollectionCadence(draft.settings, planMode ? [] : draft.steps),
    [draft.settings, draft.steps, planMode],
  );
  const changed = JSON.stringify(draft) !== JSON.stringify(config);
  const linkBase = draft.settings.portalBaseUrl || draft.resolvedPortalBaseUrl;

  const setSettings = (patch: Partial<CollectionCadenceConfig["settings"]>) =>
    setDraft((current) => ({ ...current, settings: { ...current.settings, ...patch } }));
  const setStep = (index: number, next: CollectionCadenceStep) =>
    setDraft((current) => ({
      ...current,
      steps: current.steps.map((step, position) => (position === index ? next : step)),
    }));
  const removeStep = (index: number) =>
    setDraft((current) => ({
      ...current,
      steps: current.steps.filter((_, position) => position !== index),
    }));
  const addStep = (kind: CollectionCadenceKind) =>
    setDraft((current) => {
      const used = new Set(
        current.steps.filter((step) => step.cadenceKind === kind).map((step) => step.offsetDays),
      );
      let offsetDays = kind === "WEEKLY_RENTAL" ? 1 : 3;
      while (used.has(offsetDays) && offsetDays < 90) offsetDays += 1;
      return {
        ...current,
        steps: [
          ...current.steps,
          {
            cadenceKind: kind,
            stepCode: collectionStepCode(offsetDays),
            offsetDays,
            action: "NOTIFY",
            channels: [...COLLECTION_CHANNELS],
            templateCode: defaultTemplateFor(kind, offsetDays),
            enabled: true,
            sortOrder: current.steps.length + 1,
          },
        ],
      };
    });

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(undefined);
    if (errors.length) {
      setError(errors[0]);
      return;
    }
    mutation.mutate(draft, {
      onSuccess: () => toast.success("Régua de cobrança salva."),
      onError: (cause) => setError(cause.message),
    });
  }

  return (
    <form className="collection-stack" onSubmit={handleSubmit}>
      <fieldset className="collection-fieldset">
        <legend>Funcionamento</legend>
        <label className="collection-toggle">
          <input
            type="checkbox"
            checked={draft.settings.enabled}
            onChange={(event) => setSettings({ enabled: event.target.checked })}
          />
          <span>
            <strong>Régua ligada</strong>
            <span className="muted">{texts.stopHint}</span>
          </span>
        </label>
        <div className="form-grid">
          <label className="field">
            <span className="field-label">Envio a partir de</span>
            <select
              value={draft.settings.sendWindowStartHour}
              onChange={(event) => setSettings({ sendWindowStartHour: Number(event.target.value) })}
            >
              {hours.slice(0, 24).map((hour) => (
                <option key={hour} value={hour}>{`${hour}h`}</option>
              ))}
            </select>
          </label>
          <label className="field">
            <span className="field-label">Envio até</span>
            <select
              value={draft.settings.sendWindowEndHour}
              onChange={(event) => setSettings({ sendWindowEndHour: Number(event.target.value) })}
            >
              {hours.slice(1).map((hour) => (
                <option key={hour} value={hour}>{`${hour}h`}</option>
              ))}
            </select>
          </label>
          <label className="field">
            <span className="field-label">Fuso horário</span>
            <select
              value={draft.settings.timezone}
              onChange={(event) => setSettings({ timezone: event.target.value })}
            >
              {!timezones.includes(draft.settings.timezone) && (
                <option value={draft.settings.timezone}>{draft.settings.timezone}</option>
              )}
              {timezones.map((zone) => (
                <option key={zone} value={zone}>
                  {zone.replace("America/", "").replace("_", " ")}
                </option>
              ))}
            </select>
          </label>
          <label className="field">
            <span className="field-label">Endereço do portal (segunda via)</span>
            <input
              type="url"
              inputMode="url"
              placeholder={draft.resolvedPortalBaseUrl ?? "https://cliente.parceiro.com.br"}
              value={draft.settings.portalBaseUrl ?? ""}
              onChange={(event) => setSettings({ portalBaseUrl: event.target.value || null })}
            />
            <span className="field-hint">
              Link enviado:{" "}
              {linkBase ? `${linkBase.replace(/\/+$/, "")}/segunda-via` : "/segunda-via"}
            </span>
          </label>
        </div>
        <label className="collection-toggle">
          <input
            type="checkbox"
            checked={draft.settings.requireWhatsappOptIn}
            onChange={(event) => setSettings({ requireWhatsappOptIn: event.target.checked })}
          />
          <span>
            <strong>WhatsApp só com opt-in registrado</strong>
            <span className="muted">
              Clientes que pediram para não receber (opt-out) nunca recebem, em nenhum canal.
            </span>
          </span>
        </label>
      </fieldset>

      {planMode && (
        <PlanStepsFieldset
          plan={draft.planCadence}
          onPreview={(step) =>
            draft.planCadence &&
            setPreview(planPreviewText(draft.planCadence, step, linkBase, organizationName))
          }
        />
      )}

      {!planMode &&
        COLLECTION_CADENCE_KINDS.map((kind) => {
          const rows = draft.steps
            .map((step, index) => ({ step, index }))
            .filter(({ step }) => step.cadenceKind === kind)
            .sort((left, right) => left.step.offsetDays - right.step.offsetDays);
          return (
            <fieldset className="collection-fieldset" key={kind}>
              <legend>{texts.kinds[kind]}</legend>
              {rows.length === 0 ? (
                <p className="muted">Sem passos: nenhuma mensagem para este tipo de cobrança.</p>
              ) : (
                <div className="table-scroll">
                  <table className="collection-table">
                    <thead>
                      <tr>
                        <th scope="col">Ativo</th>
                        <th scope="col">Quando</th>
                        <th scope="col">O que faz</th>
                        <th scope="col">Canais</th>
                        <th scope="col">Mensagem</th>
                        <th scope="col">
                          <span className="sr-only">Ações</span>
                        </th>
                      </tr>
                    </thead>
                    <tbody>
                      {rows.map(({ step, index }) => (
                        <StepRow
                          key={`${kind}-${index}`}
                          step={step}
                          texts={texts}
                          onChange={(next) => setStep(index, next)}
                          onRemove={() => removeStep(index)}
                          onPreview={() =>
                            setPreview(previewText(step, linkBase, organizationName))
                          }
                        />
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
              <div className="card-actions">
                <Button variant="secondary" size="sm" onClick={() => addStep(kind)}>
                  Adicionar passo
                </Button>
              </div>
            </fieldset>
          );
        })}

      {preview && (
        <div className="collection-preview" role="status">
          <span className="eyebrow">Exemplo de mensagem (dados fictícios)</span>
          <p>{preview}</p>
        </div>
      )}

      {(error || errors.length > 0) && (
        <p className="collection-note collection-note-danger" role="alert">
          {error ?? errors[0]}
        </p>
      )}

      <div className="card-actions">
        <Button
          variant="ghost"
          onClick={() =>
            setDraft((current) => ({
              ...current,
              settings: {
                ...DEFAULT_COLLECTION_SETTINGS,
                portalBaseUrl: current.settings.portalBaseUrl,
              },
              // Empresa de planos: os passos vêm das regras do plano, não do padrão.
              steps: planMode ? current.steps : cloneDefaults(),
            }))
          }
        >
          Voltar ao padrão
        </Button>
        <Button type="submit" disabled={!changed || mutation.isPending}>
          {mutation.isPending ? "Salvando..." : "Salvar régua"}
        </Button>
      </div>
    </form>
  );
}

export function CollectionCadenceCard() {
  const query = useCollectionCadence();
  const { tenant, hasModule } = useTenantRuntime();
  // Empresa com o módulo funerário vê a régua das mensalidades do plano; quem
  // tem veículos, a de parcelas e aluguel; o resto, a régua com nomes neutros.
  const planMode = hasModule("funeral_assistance");
  const texts = planMode ? planCadenceTexts : collectionCadenceTexts(tenantHasVehicles(hasModule));
  // Prévia com o nome do próprio parceiro, nunca o de outro cliente.
  const organizationName = tenant.organization?.tradeName || tenant.branding?.shortName || "";
  return (
    <section id={COLLECTION_CADENCE_ANCHOR} className="collection-card">
      <Card title="Régua de cobrança" description={texts.description}>
        {query.isLoading ? (
          <Skeleton className="detail-skeleton" />
        ) : query.error ? (
          <EmptyState title="Régua indisponível" description={query.error.message} />
        ) : query.data ? (
          <CadenceForm
            config={query.data}
            texts={texts}
            organizationName={organizationName}
            planMode={planMode}
          />
        ) : null}
      </Card>
    </section>
  );
}
