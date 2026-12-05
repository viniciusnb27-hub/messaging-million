import { useCallback, useEffect, useId, useRef, useState } from "react";
import { CircleCheck } from "lucide-react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "react-router-dom";
import { toast } from "sonner";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { BottomSheet } from "@/components/eva/vender/BottomSheet";
import { Textarea } from "@/components/ui/textarea";
import { useOnline } from "@/components/eva/vender/campo/useOnline";
import { CustomerForm } from "@/components/eva/vender/CustomerForm";
import { PlanPicker } from "@/components/eva/vender/PlanPicker";
import { ProductPicker } from "@/components/eva/vender/ProductPicker";
import { FAMILY_MIN_LIVES, stepLives } from "@/lib/eva/lives-counter";
import { formatCents } from "@/lib/eva/seller-sale";
import {
  NOVA_VENDA_NOTE_MAX,
  MENSAGEM_BLOQUEADO,
  MENSAGEM_JA_EXISTE,
  clearPrefill,
  pedidoAoSupervisorTexto,
  savePrefill,
} from "@/lib/eva/vendedor-nova-venda";
import {
  NOVA_VENDA_STEPS,
  NOVA_VENDA_STEP_TITLE,
  CHECAGEM_ERRO,
  checarNumero,
  clearDraftMemo,
  criarVenda,
  customerKindFor,
  emptyDraft,
  isDraftDirty,
  isLastStep,
  loadPlans,
  maskPhone,
  nationalDigits,
  nextStep,
  phoneIsComplete,
  prefillFor,
  prevStep,
  quoteDraft,
  readDraftMemo,
  saveDraftMemo,
  stepErrors,
  withCustomerPhone,
  withPlan,
  withProduct,
  type Checagem,
  type NovaVendaDraft,
  type NovaVendaStep,
  type StepErrors,
} from "@/lib/eva/vender/nova-venda-steps";
import { venderLeadHref, type NovaVendaSheetProps } from "@/lib/eva/vender/contract";
import type { NovaVendaResultado } from "@/lib/eva/vendedor-nova-venda";

const COPY = {
  desk: {
    title: "Nova venda",
    description: "Cadastre o cliente que você trouxe. Ele fica na sua carteira.",
    create: "Criar venda",
  },
  field: {
    title: "Venda na porta",
    description:
      "Use o WhatsApp do cliente: é por ele que a Eva confirma a venda. Ele fica na sua carteira.",
    create: "Registrar venda",
  },
} as const;

export function NovaVendaSheet({
  open,
  onOpenChange,
  empresaId,
  defaultProductCode,
  origin = "desk",
  onCreated,
}: NovaVendaSheetProps) {
  const id = useId();
  const formId = `${id}-form`;
  const navigate = useNavigate();
  const copy = COPY[origin];
  const baseDraft = useCallback(() => emptyDraft(defaultProductCode), [defaultProductCode]);

  const queryClient = useQueryClient();
  const online = useOnline();
  const [step, setStep] = useState<NovaVendaStep>(
    () => readDraftMemo(empresaId)?.step ?? "whatsapp",
  );
  const [draft, setDraft] = useState<NovaVendaDraft>(
    () => readDraftMemo(empresaId)?.draft ?? baseDraft(),
  );
  const [errors, setErrors] = useState<StepErrors>({});
  const [busy, setBusy] = useState(false);
  const [failure, setFailure] = useState("");
  const [blocked, setBlocked] = useState<NovaVendaResultado | null>(null);
  const [confirmClose, setConfirmClose] = useState(false);
  const bodyRef = useRef<HTMLDivElement>(null);

  const patch = (next: Partial<NovaVendaDraft>) => {
    setDraft((current) => ({ ...current, ...next }));
    setFailure("");
    setBlocked(null);
  };

  const reset = () => {
    clearDraftMemo();
    setStep("whatsapp");
    setDraft(baseDraft());
    setErrors({});
    setBusy(false);
    setFailure("");
    setBlocked(null);
  };

  const finishClose = () => {
    reset();
    onOpenChange(false);
  };

  // Fecha guardando o rascunho em memória (reabrir na mesma sessão continua de onde parou).
  const closeKeeping = () => {
    saveDraftMemo(empresaId, draft, step);
    onOpenChange(false);
  };

  // Fechou (X, Esc, clique fora) com algo digitado: confirma; o rascunho fica guardado.
  const requestClose = (next: boolean) => {
    if (next) return onOpenChange(true);
    if (busy) return;
    if (isDraftDirty(draft, baseDraft())) setConfirmClose(true);
    else finishClose();
  };

  const focusMain = useCallback(() => {
    window.setTimeout(() => {
      bodyRef.current?.querySelector<HTMLElement>("input, textarea")?.focus();
    }, 80);
  }, []);
  useEffect(() => {
    if (open) focusMain();
  }, [open, step, focusMain]);

  // ── Passo 1: checagem do número ──────────────────────────────────────────────────────────
  const phoneDigits = nationalDigits(draft.phone);
  const complete = phoneIsComplete(draft.phone);
  const checagem = useQuery<Checagem>({
    queryKey: ["nova-venda-checar", empresaId, phoneDigits],
    enabled: open && complete,
    staleTime: 30_000,
    retry: false,
    queryFn: () => checarNumero(empresaId, draft.phone),
  });
  const checked = complete ? checagem.data : undefined;

  // ── Passo 2: planos e cotação ────────────────────────────────────────────────────────────
  const plans = useQuery({
    queryKey: ["nova-venda-planos", empresaId, draft.productCode],
    enabled: open,
    staleTime: 60_000,
    retry: false,
    queryFn: () => loadPlans(empresaId, draft.productCode),
  });
  const plan = plans.data?.find((item) => item.planCode === draft.planCode) ?? null;
  const quote = useQuery({
    queryKey: ["nova-venda-cotacao", empresaId, draft.productCode, draft.planCode, draft.lives],
    enabled: open && plan !== null,
    staleTime: 60_000,
    retry: false,
    queryFn: () => quoteDraft(empresaId, draft, plan!),
  });

  const kind = customerKindFor(draft, plan);

  // ── Navegação entre passos ───────────────────────────────────────────────────────────────
  const openExisting = (leadId: string) => {
    toast.info(`${MENSAGEM_JA_EXISTE}. Abrindo o seu cliente.`);
    finishClose();
    if (onCreated) onCreated(leadId);
    else navigate(venderLeadHref(leadId, "venda"));
  };

  const submit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (busy) return;
    const found = stepErrors(step, draft);
    setErrors(found);
    if (Object.keys(found).length > 0) return;

    if (step === "whatsapp") {
      // Um toque só: se a conferência ainda não voltou, espera por ela aqui e já segue.
      let result: Checagem | undefined = checked;
      if (!result) {
        setBusy(true);
        try {
          result = await queryClient.fetchQuery({
            queryKey: ["nova-venda-checar", empresaId, phoneDigits],
            staleTime: 30_000,
            queryFn: () => checarNumero(empresaId, draft.phone),
          });
        } catch {
          setErrors({ phone: CHECAGEM_ERRO });
          return;
        } finally {
          setBusy(false);
        }
      }
      if (!result) return;
      if (result.status === "meu") return openExisting(result.leadId);
      if (result.status !== "livre") return;
    }
    if (!isLastStep(step)) {
      if (step === "produto") setDraft((current) => withCustomerPhone(current));
      setStep(nextStep(step));
      return;
    }

    setBusy(true);
    setFailure("");
    setBlocked(null);
    try {
      const customerDraft = { ...draft, customer: { ...draft.customer, phone: draft.phone } };
      const result = await criarVenda(empresaId, customerDraft, origin);
      if (result.status === "criado") {
        savePrefill(result.leadId, prefillFor(draft, kind, !result.whatsappValidado));
        toast.success(
          "Venda criada. Monte a proposta: ao enviar, a Eva confirma a venda com o cliente no WhatsApp.",
        );
        reset();
        onOpenChange(false);
        if (onCreated) onCreated(result.leadId);
        else navigate(venderLeadHref(result.leadId, "venda"));
      } else if (result.status === "meu") {
        clearPrefill(result.leadId);
        openExisting(result.leadId);
      } else {
        setBlocked(result);
        setStep("whatsapp");
      }
    } catch {
      setFailure("Não foi possível criar a venda. Tente novamente.");
    } finally {
      setBusy(false);
    }
  };

  const askSupervisor = async () => {
    try {
      await navigator.clipboard.writeText(pedidoAoSupervisorTexto(draft.phone));
      toast.success("Pedido copiado. Cole na conversa com o seu supervisor.");
    } catch {
      toast.error("Não foi possível copiar. Avise o seu supervisor pelo canal de sempre.");
    }
  };

  const status = blocked?.status ?? checked?.status;
  const stepNumber = NOVA_VENDA_STEPS.indexOf(step) + 1;
  const livesMin = plan?.planCode === "FAMILY" ? FAMILY_MIN_LIVES : 1;
  const livesMax = plan?.planCode === "FAMILY" ? 10 : 100000;
  const whatsappBlocks =
    step === "whatsapp" &&
    (!complete ||
      (checked !== undefined && checked.status !== "livre" && checked.status !== "meu"));
  const advanceLabel =
    step === "whatsapp" && checked?.status === "meu"
      ? "Abrir o cliente"
      : isLastStep(step)
        ? busy
          ? "Criando…"
          : copy.create
        : "Continuar";

  return (
    <>
      <BottomSheet
        open={open}
        onOpenChange={requestClose}
        title={copy.title}
        description={`Passo ${stepNumber} de ${NOVA_VENDA_STEPS.length}. ${NOVA_VENDA_STEP_TITLE[step]}. ${copy.description}`}
        footer={
          <>
            {step === "whatsapp" ? (
              <Button
                type="button"
                variant="outline"
                className="min-h-11"
                disabled={busy}
                onClick={() => requestClose(false)}
              >
                Cancelar
              </Button>
            ) : (
              <Button
                type="button"
                variant="outline"
                className="min-h-11"
                disabled={busy}
                onClick={() => setStep(prevStep(step))}
              >
                Voltar
              </Button>
            )}
            <Button
              type="submit"
              form={formId}
              className="min-h-11 flex-1 bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90 focus-visible:ring-eva-v-action"
              disabled={busy || whatsappBlocks}
            >
              {advanceLabel}
            </Button>
          </>
        }
      >
        <form id={formId} className="flex min-h-0 flex-1 flex-col" onSubmit={submit} noValidate>
          <div ref={bodyRef} className="min-h-0 flex-1 space-y-4 overflow-y-auto px-4 pb-4">
            {!online ? (
              <p role="status" className="text-sm text-foreground">
                Sem internet. O que você digitou fica guardado.
              </p>
            ) : null}
            {step === "whatsapp" ? (
              <div className="space-y-2">
                <Label htmlFor={`${id}-phone`}>WhatsApp do cliente</Label>
                <Input
                  id={`${id}-phone`}
                  type="tel"
                  inputMode="tel"
                  autoComplete="off"
                  enterKeyHint="next"
                  placeholder="(41) 99999-0000"
                  className="min-h-11 text-base"
                  value={draft.phone}
                  disabled={busy}
                  aria-invalid={Boolean(errors.phone)}
                  onChange={(event) => {
                    setErrors({});
                    patch({ phone: maskPhone(event.target.value) });
                  }}
                />
                {errors.phone ? (
                  <p role="alert" className="text-xs text-destructive">
                    {errors.phone}
                  </p>
                ) : null}
                <div role="status" aria-live="polite" className="text-sm">
                  {complete && checagem.isFetching ? (
                    <p className="text-muted-foreground">Conferindo o número…</p>
                  ) : null}
                  {complete && checagem.isError ? (
                    <p className="text-destructive">
                      Não foi possível conferir o número agora.{" "}
                      <button
                        type="button"
                        className="underline"
                        onClick={() => checagem.refetch()}
                      >
                        Tentar novamente
                      </button>
                    </p>
                  ) : null}
                  {status === "livre" && !checagem.isFetching ? (
                    <p className="flex items-center gap-1.5 font-medium text-foreground">
                      <CircleCheck className="size-4 text-success" aria-hidden="true" />
                      Número livre. Pode seguir.
                    </p>
                  ) : null}
                  {status === "meu" ? (
                    <p className="font-medium">
                      {MENSAGEM_JA_EXISTE}: já é seu. Abra o cliente e continue de onde parou.
                    </p>
                  ) : null}
                  {status === "telefone_invalido" ? (
                    <p role="alert" className="text-destructive">
                      WhatsApp inválido. Use DDD e número.
                    </p>
                  ) : null}
                  {status === "sem_funil" ? (
                    <p role="alert" className="text-destructive">
                      A sua conta ainda não está liberada para vender. Fale com a gestão.
                    </p>
                  ) : null}
                </div>
                {status === "outro" ? (
                  <div
                    role="alert"
                    className="space-y-2 rounded-[0.9rem] border border-warning p-3 text-sm"
                  >
                    <p className="font-medium">{MENSAGEM_JA_EXISTE}</p>
                    <p>
                      Ele já está na EVA e não está na sua carteira, então não dá para criar de
                      novo. Peça ao seu supervisor para ver o que fazer.
                    </p>
                    <Button
                      type="button"
                      size="sm"
                      variant="outline"
                      className="min-h-11"
                      onClick={() => void askSupervisor()}
                    >
                      Pedir ao supervisor
                    </Button>
                  </div>
                ) : null}
                {status === "bloqueado" ? (
                  <p
                    role="alert"
                    className="rounded-[0.9rem] border border-destructive p-3 text-sm"
                  >
                    {MENSAGEM_BLOQUEADO}
                  </p>
                ) : null}
              </div>
            ) : null}

            {step === "produto" ? (
              <div className="space-y-4">
                <ProductPicker
                  empresaId={empresaId}
                  value={draft.productCode}
                  onChange={(code) => setDraft((current) => withProduct(current, code))}
                  disabled={busy}
                />
                {plans.isLoading ? (
                  <p className="text-sm text-muted-foreground">Carregando os planos…</p>
                ) : plans.isError ? (
                  <p role="alert" className="text-sm text-destructive">
                    Não foi possível carregar os planos.{" "}
                    <button
                      type="button"
                      className="min-h-11 underline"
                      onClick={() => plans.refetch()}
                    >
                      Tentar novamente
                    </button>
                  </p>
                ) : plans.data && plans.data.length === 0 ? (
                  <p role="alert" className="text-sm text-muted-foreground">
                    Este produto ainda não tem plano liberado para a sua conta. Escolha outro ou
                    fale com a gestão.
                  </p>
                ) : (
                  <PlanPicker
                    plans={plans.data ?? []}
                    value={draft.planCode}
                    onChange={(code) => {
                      const chosen = plans.data?.find((item) => item.planCode === code);
                      if (chosen) setDraft((current) => withPlan(current, chosen));
                      setErrors({});
                    }}
                    disabled={busy}
                  />
                )}
                {errors.plan ? (
                  <p role="alert" className="text-xs text-destructive">
                    {errors.plan}
                  </p>
                ) : null}
                {plan?.needsLives ? (
                  <div
                    className="flex items-center gap-2"
                    role="group"
                    aria-label="Número de vidas"
                  >
                    <Button
                      type="button"
                      size="icon"
                      variant="outline"
                      className="h-11 w-11"
                      aria-label="Tirar uma vida"
                      disabled={busy || draft.lives <= livesMin}
                      onClick={() =>
                        patch({ lives: stepLives(draft.lives, -1, livesMin, livesMax) })
                      }
                    >
                      −
                    </Button>
                    <span
                      className="min-w-[5rem] text-center text-sm font-medium"
                      aria-live="polite"
                    >
                      {draft.lives} {draft.lives === 1 ? "vida" : "vidas"}
                    </span>
                    <Button
                      type="button"
                      size="icon"
                      variant="outline"
                      className="h-11 w-11"
                      aria-label="Somar uma vida"
                      disabled={busy || draft.lives >= livesMax}
                      onClick={() =>
                        patch({ lives: stepLives(draft.lives, 1, livesMin, livesMax) })
                      }
                    >
                      +
                    </Button>
                  </div>
                ) : null}
                {plan ? (
                  <div
                    className="rounded-[0.9rem] bg-eva-v-surface-sunken p-3 text-sm"
                    role="status"
                    aria-live="polite"
                  >
                    {quote.isLoading ? (
                      <p>Calculando o valor…</p>
                    ) : quote.isError || !quote.data ? (
                      <p className="text-muted-foreground">
                        O valor aparece na aba Venda, calculado pela EVA.
                      </p>
                    ) : (
                      <p className="text-lg font-semibold">
                        {formatCents(quote.data.monthlyCents)}/mês
                        {quote.data.note ? (
                          <span className="ml-2 text-xs font-normal text-muted-foreground">
                            {quote.data.note}
                          </span>
                        ) : null}
                      </p>
                    )}
                  </div>
                ) : null}
              </div>
            ) : null}

            {step === "cliente" ? (
              <div className="space-y-4">
                <CustomerForm
                  value={draft.customer}
                  onChange={(customer) => patch({ customer })}
                  kind={kind}
                  disabled={busy}
                  phoneLocked
                  documentHelp="CPF agora ou na hora da proposta"
                />
                {errors.name ? (
                  <p role="alert" className="text-xs text-destructive">
                    {errors.name}
                  </p>
                ) : null}
                {errors.document ? (
                  <p role="alert" className="text-xs text-destructive">
                    {errors.document}
                  </p>
                ) : null}
                <div className="space-y-2">
                  <Label htmlFor={`${id}-note`}>Observação (opcional)</Label>
                  <Textarea
                    id={`${id}-note`}
                    rows={2}
                    maxLength={NOVA_VENDA_NOTE_MAX}
                    value={draft.note}
                    enterKeyHint="done"
                    disabled={busy}
                    onChange={(event) => patch({ note: event.target.value })}
                  />
                </div>
                {failure ? (
                  <p role="alert" className="text-sm text-destructive">
                    {failure}
                  </p>
                ) : null}
              </div>
            ) : null}
          </div>
        </form>
      </BottomSheet>

      <AlertDialog open={confirmClose} onOpenChange={setConfirmClose}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Fechar esta venda?</AlertDialogTitle>
            <AlertDialogDescription>
              Você já preencheu dados. Eles ficam guardados enquanto você usar a Eva e voltam quando
              você abrir a venda de novo.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Continuar preenchendo</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => {
                setConfirmClose(false);
                closeKeeping();
              }}
            >
              Fechar e guardar
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
