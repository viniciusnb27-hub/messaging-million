import { useEffect, useRef, useState } from "react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import PatientTestResetPanel from "@/components/patient/PatientTestResetPanel";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  type BillingInterval,
  type MobiMedicalPlanOffer,
  type PlanCommand,
  useMobiMedicalPlanOffers,
} from "@/lib/eva/mobimedical-plan-offers";
import { isComingSoonPlan } from "@/lib/eva/mobimedical-plan-coming-soon";
import { parseMoneyToCents } from "@/lib/eva/revenda-share-view";
import {
  type PatientCatalogPlanCode,
  PATIENT_CATALOG_PLANS,
  patientCatalogPlanChoices,
} from "@/lib/eva/mobimedical-patient-catalog-plans";

const intervals: Array<{ value: BillingInterval; label: string }> = [
  { value: "monthly", label: "Mensal" },
  { value: "annual", label: "Anual" },
  { value: "one_time", label: "Pagamento único" },
];
type Draft = {
  id?: string;
  name: string;
  amount: string;
  interval: BillingInterval;
  reason: string;
};
const emptyDraft = (): Draft => ({ name: "", amount: "", interval: "monthly", reason: "" });
const formatPrice = (amountCents: number, interval: BillingInterval) =>
  `${(amountCents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" })}${interval === "monthly" ? "/mês" : interval === "annual" ? "/ano" : ""}`;
const stateTone = (state: MobiMedicalPlanOffer["commercialState"]) =>
  state === "ATIVO" ? "success" : state === "PAUSADO" ? "neutral" : "warning";
const commercialStateLabel = (state: MobiMedicalPlanOffer["commercialState"]) =>
  state === "PENDENTE DE LIBERACAO" ? "PENDENTE DE LIBERAÇÃO" : state;
// Where the offer was first registered; internal source codes never reach the screen.
const sourceLabel = (source: string | null | undefined) =>
  source === "gestor_clinica_catalog" ? "Catálogo da clínica" : "Gerenciado pela EVA";
const readableInterval = (interval: BillingInterval) =>
  intervals.find((item) => item.value === interval)?.label ?? interval;
const newIdempotencyKey = () => crypto.randomUUID();

type PlanCommandPayload =
  | Omit<Extract<PlanCommand, { action: "upsert" }>, "idempotency_key">
  | Omit<Extract<PlanCommand, { action: "pause" }>, "idempotency_key">
  | Omit<Extract<PlanCommand, { action: "activate" }>, "idempotency_key">
  | Omit<Extract<PlanCommand, { action: "approve_patient_catalog" }>, "idempotency_key">;

function commandAttemptKey(command: PlanCommandPayload | PlanCommand) {
  const payload: Record<string, unknown> = { ...command };
  delete payload.idempotency_key;
  return JSON.stringify(payload);
}

export default function MobiMedicalPlansV11Page({ embedded = false }: { embedded?: boolean }) {
  const runtime = useEvaV11Runtime();
  const offers = useMobiMedicalPlanOffers(runtime.data?.empresaId);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [activation, setActivation] = useState<MobiMedicalPlanOffer | null>(null);
  const [activationVersion, setActivationVersion] = useState("");
  const [activationReason, setActivationReason] = useState("");
  const [catalogBinding, setCatalogBinding] = useState<MobiMedicalPlanOffer | null>(null);
  const [catalogReason, setCatalogReason] = useState("");
  const [catalogPlanCode, setCatalogPlanCode] = useState<PatientCatalogPlanCode | null>(null);
  const [catalogConfirmed, setCatalogConfirmed] = useState(false);
  const [catalogReceipt, setCatalogReceipt] = useState<unknown>(null);
  const [failedCommand, setFailedCommand] = useState<PlanCommand | null>(null);
  const attempts = useRef(new Map<string, string>());
  const empresaId = runtime.data?.empresaId;
  const currentEmpresaId = useRef(empresaId);
  currentEmpresaId.current = empresaId;
  useEffect(() => {
    setDraft(null);
    setActivation(null);
    setActivationVersion("");
    setActivationReason("");
    setCatalogBinding(null);
    setCatalogReason("");
    setCatalogConfirmed(false);
    setCatalogReceipt(null);
    setFailedCommand(null);
    attempts.current.clear();
  }, [empresaId]);
  const commandFor = (payload: PlanCommandPayload): PlanCommand => {
    const key = commandAttemptKey(payload);
    const idempotencyKey = attempts.current.get(key) ?? newIdempotencyKey();
    attempts.current.set(key, idempotencyKey);
    return { ...payload, idempotency_key: idempotencyKey } as PlanCommand;
  };
  const send = async (command: PlanCommand) => {
    const originEmpresaId = empresaId;
    setFailedCommand(null);
    try {
      await offers.command.mutateAsync(command);
      if (currentEmpresaId.current !== originEmpresaId) return;
      setDraft(null);
      setActivation(null);
      setActivationVersion("");
      setActivationReason("");
      setCatalogBinding(null);
      setCatalogReason("");
      setCatalogConfirmed(false);
      attempts.current.delete(commandAttemptKey(command));
    } catch {
      if (currentEmpresaId.current !== originEmpresaId) return;
      setFailedCommand(command);
    }
  };
  const saveDraft = () => {
    if (!draft) return;
    const amount = parseMoneyToCents(draft.amount);
    if (!draft.name.trim() || amount === null || amount <= 0 || !draft.reason.trim()) return;
    void send(
      commandFor({
        action: "upsert",
        ...(draft.id ? { offer_id: draft.id } : {}),
        name: draft.name.trim(),
        amount_cents: amount,
        billing_interval: draft.interval,
        reason: draft.reason.trim(),
      }),
    );
  };
  const isRuntimePending = runtime.isLoading || (!runtime.data && !runtime.isError);
  const mutationPending = offers.command.isPending;
  const canManage = offers.query.data?.permissions.canManage === true;
  const canActivate = offers.query.data?.permissions.canActivate === true;
  const canBindPatientCatalog =
    (offers.query.data?.permissions.canBindPatientCatalog ?? true) && canActivate;
  const catalogChoices = catalogBinding ? patientCatalogPlanChoices(catalogBinding) : [];
  return (
    <div className="space-y-6 pb-10">
      {embedded ? null : (
        <PageHeader
          eyebrow="MobiMedical"
          title="Planos comerciais"
          description="Ative, pause e edite os planos que podem ser vendidos. Mudar um plano aqui não cobra ninguém nem cria contrato, benefício ou atendimento."
        />
      )}
      {runtime.data?.ownerCLevel === true ? (
        // Internal test tool: kept folded so it never competes with the plans.
        <details className="rounded-xl border border-border/70 bg-card/40 p-4">
          <summary className="cursor-pointer text-sm font-medium text-muted-foreground">
            Ferramentas de teste (contas internas)
          </summary>
          <div className="mt-4">
            <PatientTestResetPanel />
          </div>
        </details>
      ) : null}
      <GlassCard className="space-y-4 p-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <Link
            className="text-sm text-primary underline-offset-4 hover:underline"
            to="/produtos/mobimedical"
          >
            Voltar para MobiMedical
          </Link>
          <Button
            disabled={!runtime.data?.empresaId || !canManage || mutationPending}
            onClick={() => setDraft(emptyDraft())}
          >
            Novo plano
          </Button>
        </div>
        {isRuntimePending ? (
          <p className="text-sm text-muted-foreground">Carregando permissões da empresa…</p>
        ) : null}
        {runtime.isError ? (
          <p role="alert" className="text-sm text-destructive">
            Não foi possível validar a empresa selecionada.
          </p>
        ) : null}
        {!isRuntimePending && !runtime.isError && !runtime.data?.empresaId ? (
          <p role="alert" className="text-sm text-destructive">
            Selecione uma empresa para consultar os planos.
          </p>
        ) : null}
        {draft ? (
          <section
            aria-label={draft.id ? "Editar plano" : "Criar plano"}
            className="space-y-3 rounded-xl border p-4"
          >
            <h2 className="font-semibold">{draft.id ? "Editar plano" : "Novo plano"}</h2>
            <div className="grid gap-3 md:grid-cols-3">
              <label className="space-y-1 text-sm">
                <span>Nome</span>
                <Input
                  value={draft.name}
                  onChange={(event) => setDraft({ ...draft, name: event.target.value })}
                />
              </label>
              <label className="space-y-1 text-sm">
                <span>Preço (R$)</span>
                <Input
                  inputMode="decimal"
                  value={draft.amount}
                  onChange={(event) => setDraft({ ...draft, amount: event.target.value })}
                  placeholder="39,90"
                />
              </label>
              <label className="space-y-1 text-sm">
                <span>Periodicidade</span>
                <select
                  aria-label="Periodicidade"
                  className="flex h-9 w-full rounded-md border border-input bg-transparent px-3 text-sm"
                  value={draft.interval}
                  onChange={(event) =>
                    setDraft({ ...draft, interval: event.target.value as BillingInterval })
                  }
                >
                  {intervals.map((interval) => (
                    <option key={interval.value} value={interval.value}>
                      {interval.label}
                    </option>
                  ))}
                </select>
              </label>
            </div>
            <label className="block space-y-1 text-sm">
              <span>Motivo do ajuste</span>
              <Input
                value={draft.reason}
                onChange={(event) => setDraft({ ...draft, reason: event.target.value })}
                placeholder="Ex.: revisão comercial aprovada"
              />
            </label>
            <div className="flex gap-2">
              <Button
                disabled={
                  !canManage ||
                  mutationPending ||
                  !draft.name.trim() ||
                  !draft.amount ||
                  !draft.reason.trim()
                }
                onClick={saveDraft}
              >
                {mutationPending ? "Salvando…" : "Salvar como pausado"}
              </Button>
              <Button variant="outline" disabled={mutationPending} onClick={() => setDraft(null)}>
                Cancelar
              </Button>
            </div>
            <p className="text-xs text-muted-foreground">
              Planos novos ou editados ficam pausados até a liberação atômica no servidor.
            </p>
          </section>
        ) : null}
        {activation ? (
          <section
            aria-label="Confirmar ativação"
            className="space-y-3 rounded-xl border border-warning/40 p-4"
          >
            <h2 className="font-semibold">Liberar comercialização de {activation.name}</h2>
            <p className="text-sm text-muted-foreground">
              Esta confirmação apenas solicita a liberação comercial. Não cria checkout, cobrança,
              contrato ou benefício.
            </p>
            <label className="block space-y-1 text-sm">
              <span>Versão da aprovação do proprietário</span>
              <Input
                value={activationVersion}
                onChange={(event) => setActivationVersion(event.target.value)}
              />
            </label>
            <label className="block space-y-1 text-sm">
              <span>Motivo</span>
              <Input
                value={activationReason}
                onChange={(event) => setActivationReason(event.target.value)}
              />
            </label>
            <div className="flex gap-2">
              <Button
                disabled={
                  !canActivate ||
                  mutationPending ||
                  !activationVersion.trim() ||
                  !activationReason.trim()
                }
                onClick={() =>
                  void send(
                    commandFor({
                      action: "activate",
                      offer_id: activation.id,
                      version: activationVersion.trim(),
                      reason: activationReason.trim(),
                    }),
                  )
                }
              >
                {mutationPending ? "Solicitando…" : "Confirmar liberação comercial"}
              </Button>
              <Button
                variant="outline"
                disabled={mutationPending}
                onClick={() => setActivation(null)}
              >
                Cancelar
              </Button>
            </div>
            <p className="text-xs text-muted-foreground">
              A autorização de proprietário e a capacidade necessária são verificadas pelo servidor.
            </p>
          </section>
        ) : null}
        {catalogBinding ? (
          <section
            aria-label="Confirmar vínculo do catálogo do paciente"
            className="space-y-3 rounded-xl border border-primary/40 p-4"
          >
            <h2 className="font-semibold">Vincular ao portal do paciente</h2>
            <p className="text-sm text-muted-foreground">
              Esta ação apenas aprova o mapeamento do plano. Não ativa cobrança, checkout ou
              benefício.
            </p>
            {catalogChoices.length > 1 ? (
              <fieldset className="space-y-1 text-sm">
                <legend className="font-medium">Este preço serve para mais de um plano</legend>
                {catalogChoices.map((code) => (
                  <label key={code} className="flex items-center gap-2">
                    <input
                      type="radio"
                      name="patient-catalog-plan"
                      checked={catalogPlanCode === code}
                      onChange={() => setCatalogPlanCode(code)}
                    />{" "}
                    {PATIENT_CATALOG_PLANS[code].label}
                  </label>
                ))}
              </fieldset>
            ) : null}
            <label className="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                checked={catalogConfirmed}
                onChange={(event) => setCatalogConfirmed(event.target.checked)}
              />{" "}
              Confirmo o vínculo deste plano ao portal do paciente.
            </label>
            <Input
              aria-label="Motivo do vínculo"
              value={catalogReason}
              onChange={(event) => setCatalogReason(event.target.value)}
              placeholder="Motivo da aprovação"
            />
            <div className="flex gap-2">
              <Button
                disabled={
                  !catalogConfirmed || !catalogReason.trim() || !catalogPlanCode || mutationPending
                }
                onClick={async () => {
                  const planCode = catalogPlanCode;
                  const originEmpresaId = empresaId;
                  if (!planCode || !catalogChoices.includes(planCode) || !originEmpresaId) return;
                  const command = commandFor({
                    action: "approve_patient_catalog",
                    offer_id: catalogBinding.id,
                    plan_code: planCode,
                    reason: catalogReason.trim(),
                  });
                  try {
                    const result = await offers.command.mutateAsync(command);
                    if (currentEmpresaId.current !== originEmpresaId) return;
                    setCatalogReceipt(result);
                    setCatalogBinding(null);
                    attempts.current.delete(commandAttemptKey(command));
                  } catch {
                    if (currentEmpresaId.current === originEmpresaId) setFailedCommand(command);
                  }
                }}
              >
                Confirmar vínculo
              </Button>
              <Button variant="outline" onClick={() => setCatalogBinding(null)}>
                Cancelar
              </Button>
            </div>
          </section>
        ) : null}
        {catalogReceipt ? (
          <p role="status">Vínculo confirmado pelo servidor. Identificador do catálogo recebido.</p>
        ) : null}
        {offers.query.isLoading && runtime.data?.empresaId ? (
          <p className="text-sm text-muted-foreground">Carregando catálogo comercial…</p>
        ) : null}
        {offers.query.isError ? (
          <p role="alert" className="text-sm text-destructive">
            Não foi possível carregar os planos.{" "}
            <Button
              variant="link"
              className="h-auto p-0"
              onClick={() => void offers.query.refetch()}
            >
              Tentar novamente
            </Button>
          </p>
        ) : null}
        {failedCommand ? (
          <p role="alert" className="text-sm text-destructive">
            O comando não foi confirmado.{" "}
            <Button
              variant="link"
              className="h-auto p-0"
              disabled={mutationPending}
              onClick={() => void send(failedCommand)}
            >
              Tentar novamente
            </Button>
          </p>
        ) : null}
        {offers.query.data?.plans.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Não há planos comerciais disponíveis para esta empresa.
          </p>
        ) : null}
        <div className="space-y-3">
          {offers.query.data?.plans.map((plan) => (
            <article
              key={plan.id}
              className="flex flex-col justify-between gap-4 rounded-xl border p-4 md:flex-row md:items-center"
            >
              <div>
                <h2 className="font-semibold">{plan.name}</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                  {formatPrice(plan.amountCents, plan.billingInterval)} ·{" "}
                  {readableInterval(plan.billingInterval)} · {sourceLabel(plan.legacySource)}
                </p>
                <p className="mt-1 text-xs text-muted-foreground">
                  Vínculo comercial:{" "}
                  {isComingSoonPlan(plan)
                    ? "em breve — ainda não pode ser vendido"
                    : plan.commercialState === "ATIVO"
                      ? "aprovado e atual"
                      : plan.commercialState === "PAUSADO"
                        ? "pausado"
                        : "pendente de liberação"}
                </p>
              </div>
              <div className="flex flex-wrap items-center gap-2">
                {isComingSoonPlan(plan) ? (
                  <StatusBadge tone="neutral">EM BREVE</StatusBadge>
                ) : (
                  <StatusBadge tone={stateTone(plan.commercialState)}>
                    {commercialStateLabel(plan.commercialState)}
                  </StatusBadge>
                )}
                <Button
                  variant="outline"
                  disabled={!canManage || mutationPending}
                  onClick={() =>
                    setDraft({
                      id: plan.id,
                      name: plan.name,
                      amount: (plan.amountCents / 100).toFixed(2).replace(".", ","),
                      interval: plan.billingInterval,
                      reason: "",
                    })
                  }
                >
                  Editar
                </Button>
                {plan.commercialState === "ATIVO" ? (
                  <Button
                    variant="outline"
                    disabled={!canManage || mutationPending}
                    onClick={() =>
                      void send(
                        commandFor({
                          action: "pause",
                          offer_id: plan.id,
                          reason: "Pausa comercial solicitada",
                        }),
                      )
                    }
                  >
                    Pausar
                  </Button>
                ) : isComingSoonPlan(plan) ? null : (
                  <Button
                    disabled={!canActivate || mutationPending}
                    onClick={() => setActivation(plan)}
                  >
                    Ativar
                  </Button>
                )}
                {!isComingSoonPlan(plan) &&
                patientCatalogPlanChoices(plan).length &&
                canBindPatientCatalog ? (
                  <Button
                    variant="outline"
                    disabled={mutationPending}
                    onClick={() => {
                      const choices = patientCatalogPlanChoices(plan);
                      setCatalogBinding(plan);
                      setCatalogPlanCode(choices.length === 1 ? choices[0] : null);
                      setCatalogConfirmed(false);
                      setCatalogReason("");
                      setCatalogReceipt(null);
                    }}
                  >
                    Vincular ao portal do paciente
                  </Button>
                ) : null}
              </div>
            </article>
          ))}
        </div>
      </GlassCard>
    </div>
  );
}
