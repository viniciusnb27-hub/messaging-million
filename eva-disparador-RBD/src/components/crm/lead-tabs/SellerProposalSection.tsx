import { useCallback, useEffect, useId, useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { describeSendMessageError } from "@/lib/eva/conversation-errors";
import { proposalSentMessage } from "@/lib/eva/seller-handoff-client";
import { sendProposalLink } from "@/lib/eva/seller-proposal-link";
import { ProposalLinkStatusCard } from "./ProposalLinkStatusCard";
import { configuredPatientHost } from "@/lib/patient-host";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  FAMILY_MIN_LIVES,
  clampLives,
  companyMaxLives,
  familyMaxLives,
  initialLives,
  stepLives,
} from "@/lib/eva/lives-counter";
import { PERSON_PLAN_OPTIONS, formatCents } from "@/lib/eva/seller-sale";
import {
  COMPANY_NAME_MAX,
  COMPANY_NAME_MIN,
  cancelSellerProposal,
  companyLegalNameValid,
  fetchCompanyPriceTable,
  type CompanyPriceTable,
  listLeadProposals,
  proposalOpen,
  fetchPersonPlanPrices,
  quoteSellerProposal,
  type ProposalQuote,
  proposalStatusLabel,
  proposalStep,
  saveSellerProposal,
  type ProposalBillingMode,
  type ProposalCustomerKind,
  type ProposalPlanCode,
  type SellerProposal,
} from "@/lib/eva/seller-proposal-client";

const STEPS = ["Enviada", "Aceita", "Paga / ativa"] as const;

/** Texto da faixa da Empresa, a partir da cotação do servidor. */
function companyTierText(quote: ProposalQuote | null): string | null {
  const tier = quote?.tier;
  if (!quote || !tier) return null;
  if (tier.extraLifeAmountCents && quote.lives > tier.minLives) {
    return `Preço de ${tier.minLives} vidas + ${formatCents(tier.extraLifeAmountCents)} por vida acima de ${tier.minLives}`;
  }
  if (tier.bandAmountCents) return "Preço da tabela da Empresa para este número de vidas";
  // Preço por vida de hoje (flag desligada): mesma faixa que a tela já mostrava.
  const range =
    tier.maxLives === null
      ? `mais de ${(tier.minLives - 1).toLocaleString("pt-BR")} vidas`
      : `${tier.minLives} a ${tier.maxLives.toLocaleString("pt-BR")} vidas`;
  return `${range}: ${formatCents(tier.unitAmountCents)} por vida`;
}

/** Sem a regra nova (flag desligada), o contador da Empresa segue o limite de hoje. */
const COMPANY_LEGACY_MAX_LIVES = 100000;

/** Contador "− N +" de vidas; o valor mostrado ao lado é a prévia do servidor. */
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
        size="icon"
        variant="outline"
        className="h-8 w-8"
        aria-label="Tirar uma vida"
        disabled={disabled || value <= min}
        onClick={() => onChange(stepLives(value, -1, min, max))}
      >
        −
      </Button>
      <span className="min-w-[4.5rem] text-center text-sm font-medium" aria-live="polite">
        {value} {value === 1 ? "vida" : "vidas"}
      </span>
      <Button
        type="button"
        size="icon"
        variant="outline"
        className="h-8 w-8"
        aria-label="Somar uma vida"
        disabled={disabled || value >= max}
        onClick={() => onChange(stepLives(value, 1, min, max))}
      >
        +
      </Button>
    </div>
  );
}

/**
 * Proposal pre-assembly on a lead. The seller picks the plan; the customer accepts and
 * pays in the patient portal (Financeiro tab). Nothing here charges or sends a link.
 */
export function SellerProposalSection({
  empresaId,
  leadId,
  capturedLives,
  capturedKind,
  conversationId = null,
  contactName = null,
  initialPlan,
  initialDocument,
  initialCompanyName,
}: {
  empresaId: string;
  leadId: string;
  capturedLives?: number | null;
  capturedKind?: "person" | "company" | null;
  /** Nova venda do vendedor: plano, documento e razão social já digitados no formulário. */
  initialPlan?: "INDIVIDUAL" | "DUAL" | "FAMILY";
  initialDocument?: string;
  initialCompanyName?: string;
  conversationId?: string | null;
  contactName?: string | null;
}) {
  const id = useId();
  const [proposals, setProposals] = useState<SellerProposal[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState("");
  const [editing, setEditing] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [kind, setKind] = useState<ProposalCustomerKind>(
    capturedKind === "company" ? "COMPANY" : "PERSON",
  );
  const [plan, setPlan] = useState<ProposalPlanCode>("INDIVIDUAL");
  const [lives, setLives] = useState(String(capturedLives ?? 5));
  const [billingMode, setBillingMode] = useState<ProposalBillingMode>("PREPAID");
  // Familiar de 3 a N vidas: a regra (valor por pessoa a mais e máximo) e a prévia vêm do servidor.
  const [familyRule, setFamilyRule] = useState<ProposalQuote | null>(null);
  const [familyLives, setFamilyLives] = useState(FAMILY_MIN_LIVES);
  const [familyQuote, setFamilyQuote] = useState<ProposalQuote | null>(null);
  const [familyError, setFamilyError] = useState("");
  // Preço dos planos de pessoa: sempre a cotação do servidor (nenhum valor fixo na tela).
  const [planPrices, setPlanPrices] = useState<Partial<
    Record<ProposalPlanCode, number | null>
  > | null>(null);
  // Empresa: tabela (máximo de vidas) e prévia vêm do servidor; nenhum preço fixo na tela.
  const [companyTable, setCompanyTable] = useState<CompanyPriceTable | null>(null);
  const [companyQuote, setCompanyQuote] = useState<ProposalQuote | null>(null);
  const [companyError, setCompanyError] = useState("");
  const [holderCpf, setHolderCpf] = useState("");
  const [companyCnpj, setCompanyCnpj] = useState("");
  const [companyName, setCompanyName] = useState("");
  const [linkRefresh, setLinkRefresh] = useState(0);

  useEffect(() => {
    if (capturedKind) setKind(capturedKind === "company" ? "COMPANY" : "PERSON");
    if (capturedLives) setLives(String(capturedLives));
  }, [capturedKind, capturedLives]);

  // Venda criada pelo vendedor: o formulário curto já trouxe plano e documento.
  useEffect(() => {
    if (initialPlan) setPlan(initialPlan);
    const digits = (initialDocument ?? "").replace(/\D/g, "");
    if (digits.length === 11) setHolderCpf(digits);
    if (digits.length === 14 && capturedKind === "company") setCompanyCnpj(digits);
    if (initialCompanyName) setCompanyName(initialCompanyName);
  }, [initialPlan, initialDocument, initialCompanyName, capturedKind]);

  const familyMax = familyMaxLives(familyRule?.extraPersonMaxLives);
  useEffect(() => {
    if (kind !== "PERSON" || plan !== "FAMILY") return;
    let cancelled = false;
    quoteSellerProposal(empresaId, "PERSON", "FAMILY", null)
      .then((rule) => {
        if (cancelled) return;
        setFamilyRule(rule);
        // Se a IA já coletou as vidas, o contador começa nesse número.
        setFamilyLives(
          initialLives(
            capturedKind === "company" ? null : capturedLives,
            FAMILY_MIN_LIVES,
            familyMaxLives(rule.extraPersonMaxLives),
          ),
        );
      })
      .catch(() => {
        if (!cancelled) setFamilyRule(null);
      });
    return () => {
      cancelled = true;
    };
  }, [empresaId, kind, plan, capturedKind, capturedLives]);

  useEffect(() => {
    if (kind !== "PERSON" || plan !== "FAMILY" || familyLives <= FAMILY_MIN_LIVES) {
      setFamilyQuote(null);
      setFamilyError("");
      return;
    }
    let cancelled = false;
    quoteSellerProposal(empresaId, "PERSON", "FAMILY", familyLives)
      .then((quote) => {
        if (cancelled) return;
        setFamilyQuote(quote);
        setFamilyError("");
      })
      .catch((failure) => {
        if (cancelled) return;
        setFamilyQuote(null);
        setFamilyError(failure instanceof Error ? failure.message : "Não foi possível calcular.");
      });
    return () => {
      cancelled = true;
    };
  }, [empresaId, kind, plan, familyLives]);

  useEffect(() => {
    if (kind !== "PERSON") return;
    let cancelled = false;
    fetchPersonPlanPrices(empresaId).then((prices) => {
      if (!cancelled) setPlanPrices(prices);
    });
    return () => {
      cancelled = true;
    };
  }, [empresaId, kind]);

  const companyBands = companyTable?.enabled === true;
  const companyMax = companyBands
    ? companyMaxLives(companyTable?.maxLives)
    : COMPANY_LEGACY_MAX_LIVES;
  useEffect(() => {
    if (kind !== "COMPANY") return;
    let cancelled = false;
    fetchCompanyPriceTable(empresaId)
      .then((table) => {
        if (!cancelled) setCompanyTable(table);
      })
      .catch(() => {
        if (!cancelled) setCompanyTable(null);
      });
    return () => {
      cancelled = true;
    };
  }, [empresaId, kind]);

  const companyLives = Number(lives);
  useEffect(() => {
    if (kind !== "COMPANY" || !Number.isInteger(companyLives) || companyLives < 1) {
      setCompanyQuote(null);
      setCompanyError("");
      return;
    }
    let cancelled = false;
    quoteSellerProposal(empresaId, "COMPANY", "COMPANY_LIVES", companyLives)
      .then((quote) => {
        if (cancelled) return;
        setCompanyQuote(quote);
        setCompanyError("");
      })
      .catch((failure) => {
        if (cancelled) return;
        setCompanyQuote(null);
        setCompanyError(failure instanceof Error ? failure.message : "Não foi possível calcular.");
      });
    return () => {
      cancelled = true;
    };
  }, [empresaId, kind, companyLives]);

  // Lead com vidas da IA (3 ou mais, pessoa física): já abre no Familiar.
  useEffect(() => {
    if (capturedKind !== "company" && capturedLives && capturedLives >= FAMILY_MIN_LIVES) {
      setPlan("FAMILY");
    }
  }, [capturedKind, capturedLives]);

  const load = useCallback(async () => {
    setLoading(true);
    setLoadError("");
    try {
      setProposals(await listLeadProposals(empresaId, leadId));
    } catch (failure) {
      setLoadError(failure instanceof Error ? failure.message : "Não foi possível carregar.");
    } finally {
      setLoading(false);
    }
  }, [empresaId, leadId]);

  useEffect(() => {
    void load();
  }, [load]);

  const open = proposals.find((item) => proposalOpen(item.status) || item.status === "EXPIRED");
  const latestDone = proposals.find((item) => item.status === "CONFIRMED");
  const showForm = !open || editing;
  const livesNumber = Number(lives);
  const planCode: ProposalPlanCode = kind === "COMPANY" ? "COMPANY_LIVES" : plan;
  const familyExtra = kind === "PERSON" && plan === "FAMILY" && familyLives > FAMILY_MIN_LIVES;
  // Prévia do Familiar com pessoas a mais: só a cotação do servidor (nada fixo na tela).
  const companyQuoteCurrent = companyQuote?.lives === livesNumber ? companyQuote : null;
  const monthly =
    kind === "COMPANY"
      ? (companyQuoteCurrent?.monthlyAmountCents ?? null)
      : familyExtra
        ? (familyQuote?.monthlyAmountCents ?? null)
        : (planPrices?.[planCode] ?? null);
  // O PIX pré-pago do portal só aceita o preço do catálogo COMPANY_1..4; fora dele a empresa
  // fecha por fatura mensal. Quem diz é a cotação do servidor (o banco recusa o PIX também).
  const prepaidAllowed = kind === "PERSON" || companyQuoteCurrent?.prepaidAvailable === true;
  const effectiveBilling: ProposalBillingMode =
    kind === "COMPANY" && prepaidAllowed
      ? billingMode
      : kind === "COMPANY"
        ? "POSTPAID"
        : "PREPAID";
  const cpfDigits = holderCpf.replace(/\D/g, "");
  const cnpjDigits = companyCnpj.replace(/\D/g, "");
  const ready =
    !busy &&
    cpfDigits.length === 11 &&
    monthly !== null &&
    (kind === "PERSON" || (cnpjDigits.length === 14 && companyLegalNameValid(companyName)));

  const submit = async (send: boolean) => {
    if (!ready) return;
    setBusy(true);
    setError("");
    try {
      const saved = await saveSellerProposal(empresaId, {
        leadId,
        customerKind: kind,
        planCode,
        lives: kind === "COMPANY" ? livesNumber : familyExtra ? familyLives : undefined,
        billingMode: effectiveBilling,
        holderCpf: cpfDigits,
        companyCnpj: cnpjDigits,
        companyLegalName: companyName,
        send,
      });
      setEditing(false);
      await load();
      if (send) await notifyCustomer(saved.proposalId, saved.validUntil);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Não foi possível salvar.");
    } finally {
      setBusy(false);
    }
  };

  // The customer learns about the proposal on WhatsApp, through the same
  // governed path the Inbox uses (send-message: human owner of a transferred
  // conversation, flags and allowlists). Refusals are explained, never fatal.
  const notifyCustomer = async (proposalId: string, validUntil: string | null) => {
    // Proposta profissional (flag eva.proposta_profissional): o banco emite o link
    // /proposta/:token e a mensagem sai pela faixa transacional do WhatsApp.
    try {
      const link = await sendProposalLink(empresaId, proposalId);
      if (link.enabled && link.ready) {
        setLinkRefresh((value) => value + 1);
        toast.success(
          link.deliveryStatus === "PENDING"
            ? "Proposta enviada. O link vai para o cliente pelo WhatsApp."
            : "Proposta enviada. Use “Copiar link” para mandar ao cliente.",
        );
        return;
      }
    } catch (failure) {
      toast.info(failure instanceof Error ? failure.message : "Não foi possível gerar o link.");
    }
    if (!conversationId) {
      toast.info("Proposta enviada ao portal. Este lead não tem conversa no WhatsApp para avisar.");
      return;
    }
    const { error: sendError } = await supabase.functions.invoke("send-message", {
      body: {
        conversation_id: conversationId,
        text: proposalSentMessage(contactName, validUntil),
        idempotency_key: `proposal-sent:${proposalId}`,
      },
    });
    if (sendError) {
      toast.info(
        `Proposta enviada ao portal. O aviso no WhatsApp não saiu: ${await describeSendMessageError(sendError)}`,
      );
      return;
    }
    toast.success("Proposta enviada e cliente avisado no WhatsApp.");
  };

  const cancel = async () => {
    if (!open) return;
    setBusy(true);
    setError("");
    try {
      await cancelSellerProposal(empresaId, open.proposalId);
      await load();
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Não foi possível cancelar.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <section aria-label="Proposta do cliente" className="space-y-4 rounded-lg border p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="font-semibold">Proposta</h3>
        <span className="text-xs text-muted-foreground">
          Envie a proposta ou mande o link de pagamento; o cliente também pode pagar pelo portal.
        </span>
      </div>

      {loading ? (
        <p role="status" className="text-sm text-muted-foreground">
          Carregando proposta…
        </p>
      ) : loadError ? (
        <p role="alert" className="text-sm text-destructive">
          {loadError}
        </p>
      ) : null}

      {!loading && !loadError && open ? (
        <ProposalStatusCard
          proposal={open}
          busy={busy}
          customerMessage={proposalSentMessage(contactName, open.validUntil)}
          onEdit={
            open.status === "ACCEPTED"
              ? undefined
              : () => {
                  // Start from what was offered; CPF/CNPJ come back masked and are retyped.
                  if (!editing) {
                    setKind(open.customerKind);
                    if (open.customerKind === "PERSON") setPlan(open.planCode);
                    else setLives(String(open.lives));
                    setBillingMode(open.billingMode);
                    setCompanyName(open.companyLegalName ?? "");
                  }
                  setEditing((value) => !value);
                }
          }
          onCancel={
            // EXPIRED is a SENT proposal past its date: the server still cancels it.
            open.status === "DRAFT" || open.status === "SENT" || open.status === "EXPIRED"
              ? () => void cancel()
              : undefined
          }
          editing={editing}
        />
      ) : null}
      {!loading && !loadError ? (
        <ProposalLinkStatusCard empresaId={empresaId} leadId={leadId} refreshKey={linkRefresh} />
      ) : null}
      {!loading && !loadError && !open && latestDone ? (
        <ProposalStatusCard proposal={latestDone} busy={busy} editing={false} />
      ) : null}

      {!loading && !loadError && showForm ? (
        <div className="space-y-4">
          <div className="flex gap-1" role="radiogroup" aria-label="Tipo de cliente">
            {(
              [
                ["PERSON", "Pessoa física / MEI"],
                ["COMPANY", "Empresa"],
              ] as const
            ).map(([value, label]) => (
              <button
                key={value}
                type="button"
                role="radio"
                aria-checked={kind === value}
                onClick={() => setKind(value)}
                className={`rounded-md border px-3 py-1 text-sm ${
                  kind === value
                    ? "border-primary bg-primary/10 font-medium"
                    : "text-muted-foreground"
                }`}
              >
                {label}
              </button>
            ))}
          </div>

          {kind === "PERSON" ? (
            <div className="grid gap-2 sm:grid-cols-3" role="radiogroup" aria-label="Plano">
              {PERSON_PLAN_OPTIONS.map((item) => (
                <button
                  key={item.code}
                  type="button"
                  role="radio"
                  aria-checked={plan === item.code}
                  onClick={() => setPlan(item.code)}
                  className={`rounded-md border p-3 text-left text-sm ${
                    plan === item.code ? "border-primary bg-primary/10" : ""
                  }`}
                >
                  <span className="block font-medium">{item.label}</span>
                  <span className="block text-lg font-semibold">
                    {planPrices === null
                      ? "Consultando…"
                      : planPrices[item.code] == null
                        ? "Preço indisponível"
                        : `${formatCents(planPrices[item.code] as number)}/mês`}
                  </span>
                  <span className="block text-xs text-muted-foreground">{item.detail}</span>
                </button>
              ))}
              {plan === "FAMILY" ? (
                <div className="flex flex-wrap items-center gap-3 sm:col-span-3">
                  <LivesStepper
                    label="Vidas no plano Familiar"
                    value={familyLives}
                    min={FAMILY_MIN_LIVES}
                    max={familyMax}
                    disabled={busy}
                    onChange={setFamilyLives}
                  />
                  {familyRule?.extraPersonAmountCents ? (
                    <span className="text-xs text-muted-foreground">
                      Familiar + {formatCents(familyRule.extraPersonAmountCents)} por pessoa acima
                      de {FAMILY_MIN_LIVES}, por mês.
                    </span>
                  ) : null}
                  {familyError ? (
                    <span role="alert" className="text-xs text-destructive">
                      {familyError}
                    </span>
                  ) : null}
                </div>
              ) : null}
            </div>
          ) : (
            <div className="grid gap-3 sm:grid-cols-2">
              <div className="grid gap-2">
                <label className="grid gap-1 text-sm" htmlFor={`${id}-lives`}>
                  Número de vidas
                  <Input
                    id={`${id}-lives`}
                    type="number"
                    min={1}
                    max={companyMax}
                    inputMode="numeric"
                    value={lives}
                    disabled={busy}
                    onChange={(event) => setLives(event.target.value.replace(/\D/g, ""))}
                  />
                </label>
                <LivesStepper
                  label="Ajustar vidas da empresa"
                  value={clampLives(livesNumber || 1, 1, companyMax)}
                  min={1}
                  max={companyMax}
                  disabled={busy}
                  onChange={(next) => setLives(String(next))}
                />
                {companyBands ? (
                  <span className="text-xs text-muted-foreground">De 1 a {companyMax} vidas.</span>
                ) : null}
                {companyError ? (
                  <span role="alert" className="text-xs text-destructive">
                    {companyError}
                  </span>
                ) : null}
              </div>
              <div className="grid gap-1 text-sm">
                <span>Pagamento</span>
                <div className="flex flex-wrap gap-1" role="radiogroup" aria-label="Pagamento">
                  {(
                    [
                      ["PREPAID", "PIX pré-pago"],
                      ["POSTPAID", "Fatura mensal (pós-pago)"],
                    ] as const
                  ).map(([value, label]) => (
                    <button
                      key={value}
                      type="button"
                      role="radio"
                      aria-checked={effectiveBilling === value}
                      disabled={value === "PREPAID" && !prepaidAllowed}
                      onClick={() => setBillingMode(value)}
                      className={`rounded-md border px-3 py-1 disabled:cursor-not-allowed disabled:opacity-50 ${
                        effectiveBilling === value
                          ? "border-primary bg-primary/10 font-medium"
                          : "text-muted-foreground"
                      }`}
                    >
                      {label}
                    </button>
                  ))}
                </div>
                {!prepaidAllowed && companyQuoteCurrent ? (
                  <span className="text-xs text-muted-foreground">
                    {companyQuoteCurrent.priceBands
                      ? "Neste número de vidas, por enquanto só fatura mensal (o PIX do portal ainda não tem este preço)."
                      : "Acima de 4 vidas, por enquanto só fatura mensal."}
                  </span>
                ) : null}
              </div>
              <div className="grid gap-1">
                <label className="grid gap-1 text-sm" htmlFor={`${id}-company`}>
                  Razão social
                  <Input
                    id={`${id}-company`}
                    value={companyName}
                    maxLength={COMPANY_NAME_MAX}
                    aria-describedby={`${id}-company-hint`}
                    disabled={busy}
                    onChange={(event) => setCompanyName(event.target.value)}
                  />
                </label>
                <span id={`${id}-company-hint`} className="text-xs text-muted-foreground">
                  Razão social de {COMPANY_NAME_MIN} a {COMPANY_NAME_MAX} caracteres, igual ao
                  portal do cliente.
                </span>
              </div>
              <label className="grid gap-1 text-sm" htmlFor={`${id}-cnpj`}>
                CNPJ
                <Input
                  id={`${id}-cnpj`}
                  inputMode="numeric"
                  value={companyCnpj}
                  disabled={busy}
                  onChange={(event) => setCompanyCnpj(event.target.value)}
                />
              </label>
            </div>
          )}

          <label className="grid max-w-sm gap-1 text-sm" htmlFor={`${id}-cpf`}>
            {kind === "COMPANY" ? "CPF do responsável (quem entra no portal)" : "CPF do titular"}
            <Input
              id={`${id}-cpf`}
              inputMode="numeric"
              value={holderCpf}
              disabled={busy}
              onChange={(event) => setHolderCpf(event.target.value)}
            />
            {editing ? (
              <span className="text-xs text-muted-foreground">
                Por segurança, digite o CPF{kind === "COMPANY" ? " e o CNPJ" : ""} de novo.
              </span>
            ) : null}
          </label>

          <div className="rounded-md bg-muted/60 p-3 text-sm" role="status" aria-live="polite">
            {monthly === null ? (
              <p>Informe quantas vidas a empresa quer incluir.</p>
            ) : (
              <>
                <p className="text-lg font-semibold">{formatCents(monthly)}/mês</p>
                {kind === "COMPANY" && companyTierText(companyQuoteCurrent) ? (
                  <p className="text-muted-foreground">{companyTierText(companyQuoteCurrent)}</p>
                ) : null}
                <p className="mt-1 text-xs text-muted-foreground">
                  Plano mensal com fidelidade de 12 meses (multa de 30% sobre o período não usado).
                  Sem taxa de adesão. A primeira consulta é grátis, antes de contratar. O valor
                  final é calculado pela Eva ao salvar.
                </p>
              </>
            )}
          </div>

          <div className="flex flex-wrap gap-2">
            <Button disabled={!ready} onClick={() => void submit(true)}>
              {busy ? "Salvando…" : "Enviar proposta ao cliente"}
            </Button>
            <Button variant="outline" disabled={!ready} onClick={() => void submit(false)}>
              Salvar rascunho
            </Button>
          </div>
        </div>
      ) : null}

      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
    </section>
  );
}

function ProposalStatusCard({
  proposal,
  busy,
  editing,
  customerMessage,
  onEdit,
  onCancel,
}: {
  proposal: SellerProposal;
  busy: boolean;
  editing: boolean;
  customerMessage?: string;
  onEdit?: () => void;
  onCancel?: () => void;
}) {
  const step = proposalStep(proposal.status);
  // When the WhatsApp notice did not go out (no conversation, flags, allowlist),
  // the seller can still hand the same text to the customer by another channel.
  const copyMessage = async () => {
    if (!customerMessage) return;
    try {
      await navigator.clipboard.writeText(customerMessage);
      toast.success("Mensagem copiada. Cole na conversa com o cliente.");
    } catch {
      toast.error("Não foi possível copiar. Selecione e copie o texto do aviso.");
    }
  };
  return (
    <div className="space-y-3 rounded-md border bg-muted/30 p-3 text-sm">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="font-medium">
          {proposal.customerKind === "COMPANY"
            ? `${proposal.companyLegalName ?? "Empresa"} · ${proposal.lives} vidas`
            : PERSON_PLAN_OPTIONS.find((item) => item.code === proposal.planCode)?.label}{" "}
          · {formatCents(proposal.monthlyAmountCents)}/mês
          {proposal.billingMode === "POSTPAID" ? " · fatura mensal" : " · PIX"}
        </p>
        <Badge variant={proposal.status === "CONFIRMED" ? "default" : "outline"}>
          {proposalStatusLabel(proposal)}
        </Badge>
      </div>
      <ol className="flex flex-wrap gap-2" aria-label="Andamento da proposta">
        {STEPS.map((label, index) => (
          <li
            key={label}
            aria-current={step === index + 1 ? "step" : undefined}
            className={`rounded-full border px-3 py-0.5 text-xs ${
              step >= index + 1
                ? "border-primary bg-primary/10 font-medium"
                : "text-muted-foreground"
            }`}
          >
            {index + 1}. {label}
          </li>
        ))}
      </ol>
      {proposal.status === "SENT" ? (
        <p>
          <strong>Proposta pronta — o cliente aceita e paga no portal (aba Financeiro).</strong>{" "}
          Peça para ele entrar em {configuredPatientHost()} com o CPF {proposal.holderCpfMasked}.
          Vale até{" "}
          {proposal.validUntil
            ? new Date(`${proposal.validUntil}T12:00:00`).toLocaleDateString("pt-BR")
            : "—"}
          .
        </p>
      ) : proposal.status === "DRAFT" ? (
        <p>O cliente ainda não vê este rascunho. Revise e envie quando estiver tudo certo.</p>
      ) : proposal.status === "EXPIRED" ? (
        <p>A validade de 7 dias passou. Altere ou envie de novo para o cliente ver no portal.</p>
      ) : proposal.status === "ACCEPTED" ? (
        <p>
          {proposal.billingMode === "POSTPAID"
            ? "O cliente aceitou. O plano ativa quando ele aceitar a fatura mensal no aplicativo."
            : "O cliente aceitou. O plano ativa quando o PIX for pago."}
        </p>
      ) : null}
      {onEdit || onCancel || (proposal.status === "SENT" && customerMessage) ? (
        <div className="flex flex-wrap gap-2">
          {proposal.status === "SENT" && customerMessage ? (
            <Button size="sm" variant="outline" onClick={() => void copyMessage()}>
              Copiar mensagem para o cliente
            </Button>
          ) : null}
          {onEdit ? (
            <Button size="sm" variant="outline" disabled={busy} onClick={onEdit}>
              {editing ? "Fechar alteração" : "Alterar proposta"}
            </Button>
          ) : null}
          {onCancel ? (
            <Button size="sm" variant="ghost" disabled={busy} onClick={onCancel}>
              Cancelar proposta
            </Button>
          ) : null}
        </div>
      ) : null}
    </div>
  );
}
