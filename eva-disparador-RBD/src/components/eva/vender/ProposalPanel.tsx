import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { toast } from "sonner";
import { Link } from "react-router-dom";
import { Check } from "lucide-react";
import { rawRpc } from "@/integrations/supabase/rpc";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import { cn } from "@/lib/utils";
import { describeSendMessageError } from "@/lib/eva/conversation-errors";
import { FAMILY_FALLBACK_MAX_LIVES, FAMILY_MIN_LIVES, clampLives } from "@/lib/eva/lives-counter";
import { companyLegalNameValid, isKnownProposalMessage } from "@/lib/eva/seller-proposal-client";
import { sendProposalLink } from "@/lib/eva/seller-proposal-link";
import { formatCents } from "@/lib/eva/seller-sale";
import { clearPrefill, peekPrefill } from "@/lib/eva/vendedor-nova-venda";
import {
  RPC_FIRST_CONTACT_ENQUEUE,
  VENDER_PRODUCT_LABEL,
  VENDER_ROUTES,
  firstContactResultSchema,
  type FirstContactResult,
  type CustomerDraft,
  type CustomerKind,
  type ProductPlan,
  type ProposalPanelProps,
  type ProposalView,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";
import { formatCpf, isValidCpf, isValidDocument, normalizeDocument } from "@/lib/eva/vender/masks";
import {
  getAdapter,
  type BillingChoice,
  type QuoteInputWithBilling,
  type QuoteResultExt,
  type SaveProposalInputExt,
} from "@/lib/eva/vender/product-adapter";
import { CustomerForm } from "./CustomerForm";
import { PaymentLive } from "./PaymentLive";
import { PlanPicker } from "./PlanPicker";
import { ProductPicker } from "./ProductPicker";
import { ProposalTimeline } from "./ProposalTimeline";

const EMPTY_CUSTOMER: CustomerDraft = {
  name: "",
  phone: "",
  document: "",
  companyLegalName: "",
  email: "",
  postalCode: "",
  city: "",
  state: "",
};

const COMPANY_MAX_LIVES = 100_000;
const DRAFT_KEY = (leadId: string) => `eva.vender.draft.v1:${leadId}`;

/**
 * Rascunho local (sessionStorage, some ao fechar a aba): só o necessário para continuar. Telefone e
 * CPF/CNPJ nunca ficam inteiros no navegador; do telefone, no máximo os 4 últimos dígitos.
 */
type LocalDraft = {
  productCode: VenderProductCode | null;
  kind: CustomerKind;
  planCode: string | null;
  lives: number;
  billing: BillingChoice;
  customer: { name: string; companyLegalName: string; phoneLast4: string };
};

function readLocalDraft(leadId: string): LocalDraft | null {
  try {
    const raw = window.sessionStorage.getItem(DRAFT_KEY(leadId));
    return raw ? (JSON.parse(raw) as LocalDraft) : null;
  } catch {
    return null;
  }
}

function writeLocalDraft(leadId: string, draft: LocalDraft) {
  try {
    window.sessionStorage.setItem(DRAFT_KEY(leadId), JSON.stringify(draft));
  } catch {
    // Navegador sem armazenamento: o rascunho local é só uma conveniência.
  }
}

function clearLocalDraft(leadId: string) {
  try {
    window.sessionStorage.removeItem(DRAFT_KEY(leadId));
  } catch {
    // Sem armazenamento: nada a limpar.
  }
}

function LivesStepper({
  label,
  value,
  min,
  max,
  disabled,
  onChange,
}: {
  label: string;
  value: number;
  min: number;
  max: number;
  disabled?: boolean;
  onChange: (next: number) => void;
}) {
  return (
    <div className="flex items-center gap-2" role="group" aria-label={label}>
      <Button
        type="button"
        variant="outline"
        className="size-11"
        aria-label="Tirar uma vida"
        disabled={disabled || value <= min}
        onClick={() => onChange(clampLives(value - 1, min, max))}
      >
        −
      </Button>
      <span className="min-w-20 text-center text-sm font-medium" aria-live="polite">
        {value} {value === 1 ? "vida" : "vidas"}
      </span>
      <Button
        type="button"
        variant="outline"
        className="size-11"
        aria-label="Somar uma vida"
        disabled={disabled || value >= max}
        onClick={() => onChange(clampLives(value + 1, min, max))}
      >
        +
      </Button>
    </div>
  );
}

/** Confirmação da venda pela Eva (lead sem conversa). Sem a RPC no banco, vale como "desligada". */
async function requestFirstContact(empresaId: string, leadId: string): Promise<FirstContactResult> {
  const off: FirstContactResult = {
    status: "disabled",
    message: "A confirmação automática está desligada.",
    scheduledFor: null,
  };
  try {
    const { data, error } = await rawRpc(RPC_FIRST_CONTACT_ENQUEUE, {
      p_empresa_id: empresaId,
      p_lead_id: leadId,
    });
    if (error) return off;
    const parsed = firstContactResultSchema.safeParse(data);
    return parsed.success ? parsed.data : off;
  } catch {
    return off;
  }
}

const FIRST_CONTACT_TEXT: Record<FirstContactResult["status"], string> = {
  queued: "A Eva vai confirmar a compra com o cliente pelo WhatsApp agora.",
  already_sent: "A Eva já confirmou esta venda com o cliente.",
  already_sent_phone:
    "Este telefone já recebeu uma confirmação há pouco. A Eva não manda outra agora: fale com o cliente pela conversa.",
  limit_seller_day:
    "Você chegou ao limite de confirmações de hoje. A Eva manda as próximas amanhã.",
  limit_company_day: "A empresa chegou ao limite de confirmações de hoje. Fale com o supervisor.",
  has_conversation: "O cliente já escreveu: a proposta segue pela conversa.",
  no_open_proposal: "Monte a proposta antes de pedir a confirmação.",
  opted_out: "Este cliente pediu para não receber mensagens.",
  disabled: "A confirmação automática está desligada.",
  not_allowed: "Só quem criou a venda no portal pode pedir a confirmação.",
  origin_not_audited: "A confirmação pela Eva vale só para venda de campo.",
};

/** Só repassa mensagens em português já mapeadas; o resto vira texto fixo (nada técnico na tela). */
function errorMessage(failure: unknown, fallback: string) {
  return failure instanceof Error && isKnownProposalMessage(failure.message)
    ? failure.message
    : fallback;
}

const FIELD_CLASS = "min-h-11 border-eva-v-border bg-eva-v-surface-sunken";
const CHIP_CLASS =
  "inline-flex min-h-11 items-center gap-2 rounded-full border border-eva-v-border px-4 text-sm transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface disabled:cursor-not-allowed disabled:opacity-50 motion-reduce:transition-none";
const CHIP_ON = "border-eva-v-action bg-eva-v-action-soft";

type PanelProps = ProposalPanelProps & { contactNumber?: string | null };

/**
 * Aba Venda: produto, plano e vidas, cliente, revisar e enviar. A cotação vem sempre do adaptador
 * (servidor); a tela nunca calcula preço. Tem rascunho automático local (sem documento) e o
 * rascunho no servidor só quando o vendedor pede.
 */
export function ProposalPanel({
  empresaId,
  leadId,
  contactName,
  productCode,
  conversationId,
  captured,
  contactNumber,
}: PanelProps) {
  const [product, setProduct] = useState<VenderProductCode | null>(productCode);
  const [kind, setKind] = useState<CustomerKind>(
    captured?.kind === "COMPANY" ? "COMPANY" : "PERSON",
  );
  const [plans, setPlans] = useState<ProductPlan[] | null>(null);
  const [plansError, setPlansError] = useState("");
  const [planCode, setPlanCode] = useState<string | null>(null);
  const [lives, setLives] = useState(captured?.lives && captured.lives > 0 ? captured.lives : 1);
  const [billing, setBilling] = useState<BillingChoice>("PIX");
  const [customer, setCustomer] = useState<CustomerDraft>({
    ...EMPTY_CUSTOMER,
    name: contactName ?? "",
    phone: contactNumber ?? "",
  });
  const [aiFilled, setAiFilled] = useState<(keyof CustomerDraft)[]>([]);
  const [holderCpf, setHolderCpf] = useState("");
  const [quote, setQuote] = useState<QuoteResultExt | null>(null);
  const [quoteError, setQuoteError] = useState("");
  const [proposals, setProposals] = useState<ProposalView[] | null>(null);
  const [loadError, setLoadError] = useState("");
  const [editing, setEditing] = useState(false);
  const [busy, setBusy] = useState(false);
  const [confirmCancel, setConfirmCancel] = useState(false);
  const [error, setError] = useState("");
  const restored = useRef(false);
  const [firstContact, setFirstContact] = useState<FirstContactResult | null>(null);

  const adapter = useMemo(() => (product ? getAdapter(product) : null), [product]);

  // Rascunho local do lead (sem CPF/CNPJ).
  useEffect(() => {
    if (restored.current) return;
    restored.current = true;
    const draft = readLocalDraft(leadId);
    if (draft) {
      if (!productCode && draft.productCode) setProduct(draft.productCode);
      setKind(draft.kind);
      if (draft.planCode) setPlanCode(draft.planCode);
      setLives(draft.lives);
      setBilling(draft.billing);
      setCustomer((current) => ({
        ...current,
        name: draft.customer?.name ?? current.name,
        companyLegalName: draft.customer?.companyLegalName ?? current.companyLegalName,
      }));
    }
    // Dados da Nova venda (inclui o CPF/CNPJ, que não vai no rascunho): o vendedor não digita duas vezes.
    const pre = peekPrefill(leadId);
    if (pre) {
      setKind(pre.kind);
      setPlanCode(pre.plan);
      setLives(pre.lives);
      setCustomer((current) => ({
        ...current,
        name: pre.name || current.name,
        document: pre.document || current.document,
      }));
      const filled: (keyof CustomerDraft)[] = [];
      if (pre.name) filled.push("name");
      if (pre.document) filled.push("document");
      setAiFilled(filled);
    }
  }, [leadId, productCode]);

  useEffect(() => {
    if (!restored.current) return;
    const timer = setTimeout(() => {
      writeLocalDraft(leadId, {
        productCode: product,
        kind,
        planCode,
        lives,
        billing,
        customer: {
          name: customer.name,
          companyLegalName: customer.companyLegalName,
          phoneLast4: customer.phone.replace(/D/g, "").slice(-4),
        },
      });
    }, 500);
    return () => clearTimeout(timer);
  }, [leadId, product, kind, planCode, lives, billing, customer]);

  // Planos do produto escolhido.
  useEffect(() => {
    if (!adapter) {
      setPlans(null);
      return;
    }
    let cancelled = false;
    setPlans(null);
    setPlansError("");
    adapter
      .listPlans(empresaId)
      .then((list) => {
        if (!cancelled) setPlans(list);
      })
      .catch((failure) => {
        if (!cancelled) {
          setPlans([]);
          setPlansError(errorMessage(failure, "Não foi possível carregar os planos agora."));
        }
      });
    return () => {
      cancelled = true;
    };
  }, [adapter, empresaId]);

  const visiblePlans = useMemo(
    () => (plans ?? []).filter((plan) => plan.customerKinds.includes(kind)),
    [plans, kind],
  );

  useEffect(() => {
    if (visiblePlans.length === 0) return;
    if (planCode && visiblePlans.some((plan) => plan.planCode === planCode)) return;
    const family =
      kind === "PERSON" && (captured?.lives ?? 0) >= FAMILY_MIN_LIVES
        ? visiblePlans.find((plan) => plan.needsLives)
        : undefined;
    setPlanCode((family ?? visiblePlans[0]).planCode);
  }, [visiblePlans, planCode, kind, captured?.lives]);

  const plan = visiblePlans.find((item) => item.planCode === planCode) ?? null;
  const livesMin = kind === "COMPANY" ? 1 : FAMILY_MIN_LIVES;
  const livesMax = kind === "COMPANY" ? COMPANY_MAX_LIVES : FAMILY_FALLBACK_MAX_LIVES;
  const needsLives = plan?.needsLives === true;
  const livesValue = needsLives ? clampLives(lives, livesMin, livesMax) : null;

  // Cotação ao vivo: sempre do servidor, pelo adaptador.
  useEffect(() => {
    if (!adapter || !plan || !product) {
      setQuote(null);
      setQuoteError("");
      return;
    }
    let cancelled = false;
    setQuote(null);
    setQuoteError("");
    const input: QuoteInputWithBilling = {
      empresaId,
      productCode: product,
      customerKind: kind,
      planCode: plan.planCode,
      lives: livesValue,
    };
    adapter
      .quote(input)
      .then((result) => {
        if (!cancelled) setQuote(result);
      })
      .catch((failure) => {
        if (!cancelled)
          setQuoteError(errorMessage(failure, "Não foi possível calcular o valor agora."));
      });
    return () => {
      cancelled = true;
    };
  }, [adapter, empresaId, product, kind, plan, livesValue]);

  const load = useCallback(async () => {
    if (!adapter) {
      setProposals([]);
      return;
    }
    setLoadError("");
    try {
      setProposals(await adapter.listProposals(empresaId, leadId));
    } catch (failure) {
      setProposals([]);
      setLoadError(errorMessage(failure, "Não foi possível carregar a proposta. Atualize a tela."));
    }
  }, [adapter, empresaId, leadId]);

  useEffect(() => {
    setProposals(null);
    void load();
  }, [load]);

  const open = proposals?.find((item) =>
    ["DRAFT", "SENT", "ACCEPTED", "EXPIRED"].includes(item.status),
  );
  const done = proposals?.find((item) => item.status === "CONFIRMED");
  const shown = open ?? done ?? null;
  const showForm = !shown || editing;

  const effectiveBilling: BillingChoice =
    kind === "PERSON" ? "PIX" : quote?.prepaidAvailable === false ? "INVOICE" : billing;
  const customerKinds: CustomerKind[] = ["PERSON", "COMPANY"];
  const nameOk = product === "MOBIMEDICAL" || customer.name.trim().length >= 2;
  const ready =
    !busy &&
    quote !== null &&
    plan !== null &&
    nameOk &&
    isValidDocument(customer.document, kind) &&
    (kind === "PERSON" ||
      (companyLegalNameValid(customer.companyLegalName) && isValidCpf(holderCpf)));

  const notifyCustomer = async (saved: ProposalView) => {
    if (!adapter) return;
    if (saved.productCode === "MOBIMEDICAL") {
      try {
        const link = await sendProposalLink(empresaId, saved.proposalId);
        if (link.enabled && link.ready) {
          toast.success(
            link.deliveryStatus === "PENDING"
              ? "Proposta enviada. A Eva vai confirmar a venda com o cliente no WhatsApp."
              : "Proposta salva. A Eva ainda não conseguiu avisar o cliente. Toque em Avisar o cliente de novo em instantes.",
          );
          return;
        }
      } catch (failure) {
        toast.info(errorMessage(failure, "Não foi possível avisar o cliente agora."));
      }
    }
    if (!conversationId) {
      toast.info("Proposta enviada. Este lead não tem conversa no WhatsApp para avisar.");
      return;
    }
    const { error: sendError } = await supabase.functions.invoke("send-message", {
      body: {
        conversation_id: conversationId,
        text: adapter.customerMessage({ contactName, validUntil: saved.validUntil }),
        idempotency_key: `proposal-sent:${saved.proposalId}`,
      },
    });
    if (sendError) {
      toast.info(
        `Proposta enviada. O aviso no WhatsApp não saiu: ${await describeSendMessageError(sendError)}`,
      );
      return;
    }
    toast.success("Proposta enviada e cliente avisado no WhatsApp.");
  };

  const submit = async (send: boolean) => {
    if (!adapter || !plan || !product || !ready) return;
    setBusy(true);
    setError("");
    try {
      const input: SaveProposalInputExt = {
        empresaId,
        leadId,
        quote: {
          empresaId,
          productCode: product,
          customerKind: kind,
          planCode: plan.planCode,
          lives: livesValue,
        },
        customer,
        send,
        billing: effectiveBilling,
        holderCpf: kind === "COMPANY" ? holderCpf.replace(/\D/g, "") : undefined,
      };
      const saved = await adapter.saveProposal(input);
      setEditing(false);
      await load();
      if (send) {
        clearLocalDraft(leadId);
        clearPrefill(leadId);
        if (conversationId) {
          await notifyCustomer(saved);
        } else {
          // Lead sem conversa: a Eva confirma a venda sozinha com o cliente no WhatsApp.
          const result = await requestFirstContact(empresaId, leadId);
          setFirstContact(result);
          if (result.status === "queued") toast.success(FIRST_CONTACT_TEXT.queued);
        }
      } else {
        toast.success("Rascunho salvo. O cliente ainda não vê nada.");
      }
    } catch (failure) {
      setError(errorMessage(failure, "Não foi possível salvar a proposta. Tente novamente."));
    } finally {
      setBusy(false);
    }
  };

  const cancel = async () => {
    if (!adapter || !open) return;
    setBusy(true);
    setError("");
    try {
      await adapter.cancelProposal(empresaId, open.proposalId);
      setConfirmCancel(false);
      await load();
    } catch (failure) {
      setError(errorMessage(failure, "Não foi possível cancelar a proposta. Tente novamente."));
    } finally {
      setBusy(false);
    }
  };

  const startEditing = () => {
    if (!editing && open) {
      setProduct(open.productCode);
      setPlanCode(open.planCode);
      if (open.lives > 0) setLives(open.lives);
      setBilling(open.billing);
    }
    setEditing((value) => !value);
  };

  if (proposals === null) {
    return (
      <div role="status" aria-label="Carregando a venda" className="grid gap-3">
        <Skeleton className="h-10 w-full" />
        <Skeleton className="h-32 w-full" />
      </div>
    );
  }

  return (
    <section aria-label="Venda" className="grid gap-4">
      {loadError ? (
        <div role="alert" className="flex flex-wrap items-center gap-2 text-sm text-destructive">
          <span>{loadError}</span>
          <Button type="button" size="sm" variant="outline" onClick={() => void load()}>
            Tentar novamente
          </Button>
        </div>
      ) : null}

      {shown ? (
        <div className="grid gap-3 rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised p-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h3 className="font-semibold">
              {VENDER_PRODUCT_LABEL[shown.productCode]} · {shown.planLabel}
            </h3>
            <span className="text-sm">
              {formatCents(shown.monthlyCents)}/mês
              {shown.lives > 1 ? ` · ${shown.lives} vidas` : ""}
            </span>
          </div>
          <ProposalTimeline status={shown.status} nextStepText={shown.nextStepText} />
          <PaymentLive
            empresaId={empresaId}
            proposal={shown}
            onUpdate={(list) => setProposals(list)}
          />
          {shown.validUntil ? (
            <p className="text-xs text-muted-foreground">
              Vale até {new Date(`${shown.validUntil}T12:00:00`).toLocaleDateString("pt-BR")}.
            </p>
          ) : null}
          <div className="flex flex-wrap gap-2">
            {shown.status === "SENT" || shown.status === "EXPIRED" ? (
              <Button
                type="button"
                variant="outline"
                className="min-h-11"
                disabled={busy}
                onClick={() => void notifyCustomer(shown)}
              >
                Avisar o cliente de novo
              </Button>
            ) : null}
            {shown.status === "DRAFT" || shown.status === "SENT" || shown.status === "EXPIRED" ? (
              <Button
                type="button"
                variant="outline"
                className="min-h-11"
                disabled={busy}
                onClick={startEditing}
              >
                {editing ? "Fechar edição" : "Editar proposta"}
              </Button>
            ) : null}
            {shown.status === "DRAFT" || shown.status === "SENT" || shown.status === "EXPIRED" ? (
              confirmCancel ? (
                <div
                  role="alertdialog"
                  aria-label="Confirmar cancelamento"
                  className="grid w-full gap-2 rounded-[0.9rem] border border-eva-v-border p-3 text-sm"
                >
                  <p>
                    Cancelar a proposta de {contactName || customer.name || "este cliente"}? O
                    cliente não poderá mais aceitar.
                  </p>
                  <div className="flex flex-wrap gap-2">
                    <Button
                      type="button"
                      variant="destructive"
                      className="min-h-11"
                      disabled={busy}
                      onClick={() => void cancel()}
                    >
                      Sim, cancelar
                    </Button>
                    <Button
                      type="button"
                      variant="outline"
                      className="min-h-11"
                      disabled={busy}
                      onClick={() => setConfirmCancel(false)}
                    >
                      Voltar
                    </Button>
                  </div>
                </div>
              ) : (
                <Button
                  type="button"
                  variant="ghost"
                  className="min-h-11 text-destructive"
                  disabled={busy}
                  onClick={() => setConfirmCancel(true)}
                >
                  Cancelar proposta
                </Button>
              )
            ) : null}
          </div>
        </div>
      ) : null}

      {firstContact ? (
        <div
          role="status"
          className="grid gap-1 rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised p-3 text-sm"
        >
          <p>{FIRST_CONTACT_TEXT[firstContact.status]}</p>
          {firstContact.status === "disabled" ||
          firstContact.status === "opted_out" ||
          firstContact.status === "no_open_proposal" ? (
            <p className="text-[13px] text-muted-foreground">
              Plano B: peça para o cliente escrever primeiro pelo QR “Fale com a Eva”, que fica em{" "}
              <Link className="underline" to={VENDER_ROUTES.field}>
                Campo
              </Link>
              .
            </p>
          ) : null}
        </div>
      ) : null}

      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}

      {showForm ? (
        <div className="grid gap-5">
          <section aria-label="1. Produto" className="grid gap-2">
            <h3 className="text-sm font-semibold">1. Produto</h3>
            <ProductPicker
              empresaId={empresaId}
              value={product}
              onChange={(code) => {
                setProduct(code);
                setPlanCode(null);
              }}
              disabled={busy}
            />
          </section>

          {!product ? (
            <p className="text-sm text-muted-foreground">
              Escolha o produto para ver os planos e o valor.
            </p>
          ) : plans === null ? (
            <Skeleton className="h-20 w-full" role="status" aria-label="Carregando planos" />
          ) : plans.length === 0 ? (
            <p role="status" className="text-sm text-muted-foreground">
              {plansError || "Este produto ainda não tem plano para vender. Avise o financeiro."}
            </p>
          ) : (
            <>
              <section aria-label="2. Plano e vidas" className="grid gap-3">
                <h3 className="text-sm font-semibold">2. Plano e vidas</h3>
                <div className="flex gap-2" role="radiogroup" aria-label="Tipo de cliente">
                  {customerKinds.map((item) => (
                    <button
                      key={item}
                      type="button"
                      role="radio"
                      aria-checked={kind === item}
                      disabled={busy}
                      onClick={() => {
                        setKind(item);
                        setPlanCode(null);
                        setCustomer((current) => ({ ...current, document: "" }));
                      }}
                      className={cn(CHIP_CLASS, kind === item && CHIP_ON)}
                    >
                      {kind === item ? <Check className="size-4" aria-hidden /> : null}
                      {item === "PERSON" ? "Pessoa" : "Empresa"}
                    </button>
                  ))}
                </div>
                <PlanPicker
                  plans={visiblePlans}
                  value={planCode}
                  onChange={setPlanCode}
                  disabled={busy}
                />
                {needsLives ? (
                  <div className="grid gap-1">
                    <Label htmlFor="proposal-lives">
                      {kind === "COMPANY" ? "Vidas da empresa" : "Vidas no plano"}
                    </Label>
                    <div className="flex flex-wrap items-center gap-3">
                      <LivesStepper
                        label="Ajustar vidas"
                        value={livesValue ?? livesMin}
                        min={livesMin}
                        max={livesMax}
                        disabled={busy}
                        onChange={setLives}
                      />
                      {kind === "COMPANY" ? (
                        <Input
                          id="proposal-lives"
                          className={cn(FIELD_CLASS, "w-24")}
                          inputMode="numeric"
                          value={String(livesValue ?? livesMin)}
                          disabled={busy}
                          onChange={(event) =>
                            setLives(
                              clampLives(
                                Number(event.target.value.replace(/\D/g, "")),
                                1,
                                livesMax,
                              ),
                            )
                          }
                        />
                      ) : null}
                    </div>
                  </div>
                ) : null}
                {kind === "COMPANY" && quote && quote.prepaidAvailable !== false ? (
                  <div className="grid gap-1">
                    <span className="text-sm font-medium" id="proposal-billing-label">
                      Pagamento
                    </span>
                    <div
                      className="flex flex-wrap gap-2"
                      role="radiogroup"
                      aria-labelledby="proposal-billing-label"
                    >
                      {(
                        [
                          ["PIX", "PIX (pré-pago)"],
                          ["INVOICE", "Fatura mensal (pós-pago)"],
                        ] as const
                      ).map(([value, label]) => (
                        <button
                          key={value}
                          type="button"
                          role="radio"
                          aria-checked={billing === value}
                          disabled={busy}
                          onClick={() => setBilling(value)}
                          className={cn(CHIP_CLASS, billing === value && CHIP_ON)}
                        >
                          {billing === value ? <Check className="size-4" aria-hidden /> : null}
                          {label}
                        </button>
                      ))}
                    </div>
                  </div>
                ) : null}
              </section>

              <section aria-label="3. Cliente" className="grid gap-3">
                <h3 className="text-sm font-semibold">3. Cliente</h3>
                <CustomerForm
                  value={customer}
                  onChange={setCustomer}
                  kind={kind}
                  aiFilled={aiFilled}
                  disabled={busy}
                />
                {kind === "COMPANY" ? (
                  <div className="grid max-w-sm gap-1">
                    <Label htmlFor="proposal-holder-cpf">
                      CPF do responsável (quem entra no portal)
                    </Label>
                    <Input
                      id="proposal-holder-cpf"
                      className={FIELD_CLASS}
                      inputMode="numeric"
                      autoComplete="off"
                      value={formatCpf(holderCpf)}
                      disabled={busy}
                      onChange={(event) =>
                        setHolderCpf(normalizeDocument(event.target.value, "PERSON"))
                      }
                    />
                  </div>
                ) : null}
                <p className="text-xs text-muted-foreground">
                  Por segurança, o CPF e o CNPJ não ficam salvos no rascunho do navegador.
                </p>
              </section>

              <section
                aria-label="4. Revisar e enviar"
                className="grid gap-3 rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised p-4"
              >
                <h3 className="text-sm font-semibold">4. Revisar e enviar</h3>
                <p aria-live="polite" className="text-sm">
                  {quote ? (
                    <>
                      <span className="text-lg font-semibold">
                        {formatCents(quote.monthlyCents)}
                      </span>
                      <span className="text-muted-foreground">
                        {" "}
                        por mês{effectiveBilling === "INVOICE" ? ", em fatura mensal" : ", no PIX"}
                      </span>
                    </>
                  ) : quoteError ? (
                    <span role="alert" className="text-destructive">
                      {quoteError}
                    </span>
                  ) : (
                    <span className="text-muted-foreground">Calculando o valor…</span>
                  )}
                </p>
                {quote?.note ? <p className="text-xs text-muted-foreground">{quote.note}</p> : null}
                <p className="text-xs text-muted-foreground">
                  O valor é o da tabela de preços. Ao enviar, a Eva confirma a venda com o cliente
                  no WhatsApp. Ele aceita e paga no próprio celular. Nada é cobrado agora.
                </p>
                <div className="sticky bottom-0 -mx-3 flex flex-wrap gap-2 border-t border-eva-v-border bg-eva-v-surface-raised px-3 py-3">
                  <Button
                    type="button"
                    className="min-h-11 w-full bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90 sm:w-auto"
                    disabled={!ready}
                    onClick={() => void submit(true)}
                  >
                    {busy ? "Enviando…" : "Enviar proposta"}
                  </Button>
                  <Button
                    type="button"
                    variant="outline"
                    className="min-h-11"
                    disabled={!ready}
                    onClick={() => void submit(false)}
                  >
                    Salvar rascunho
                  </Button>
                </div>
                {!ready && !busy ? (
                  <p className="text-xs text-muted-foreground">
                    Para enviar, preencha o{" "}
                    {kind === "COMPANY" ? "CNPJ, a razão social e o CPF do responsável" : "CPF"}
                    {product !== "MOBIMEDICAL" ? " e o nome" : ""} e espere o valor aparecer.
                  </p>
                ) : null}
              </section>
            </>
          )}
        </div>
      ) : null}
    </section>
  );
}
