import { useEffect, useId, useRef, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { isComingSoonPlan } from "@/lib/eva/mobimedical-plan-coming-soon";
import { businessDatePlusDays } from "@/lib/eva/business-date";
import {
  classifySaleRefusal,
  readFunctionRefusal,
  type SaleRefusalKind,
} from "@/lib/eva/seller-sale";
import type { Lead } from "../types";

type Offer = {
  id: string;
  name: string;
  amount_cents: number;
  billing_interval: string;
  sale_approval: { version?: string } | null;
};
type Message = { id: string; role: string; content: string | null; created_at: string };
type Query<T> = PromiseLike<{ data: T[] | null; error: { message?: string } | null }> & {
  select(columns: string): Query<T>;
  eq(column: string, value: unknown): Query<T>;
  not(column: string, operator: string, value: unknown): Query<T>;
  order(column: string, options: { ascending: boolean }): Query<T>;
  limit(count: number): Query<T>;
};
const nativeTable = supabase.from.bind(supabase) as unknown as <T>(table: string) => Query<T>;

type CheckoutState = {
  intentId: string;
  status: "CREATED" | "UNKNOWN" | "IN_PROGRESS";
  checkoutUrl?: string;
};

function approvedCheckoutUrl(value: unknown): value is string {
  if (typeof value !== "string") return false;
  try {
    const url = new URL(value);
    return (
      url.protocol === "https:" &&
      ["www.asaas.com", "asaas.com"].includes(url.hostname) &&
      !url.username &&
      !url.password &&
      !url.port
    );
  } catch {
    return false;
  }
}

/** Mount with a scoped key so a late response cannot cross client boundaries. */
export function NativeSaleCheckoutSection({
  empresaId,
  contractId,
  installmentId,
  onChanged,
}: {
  empresaId: string;
  contractId: string;
  installmentId: string;
  onChanged: () => void;
}) {
  const [acknowledged, setAcknowledged] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [refusal, setRefusal] = useState<Exclude<SaleRefusalKind, "failed"> | null>(null);
  const [result, setResult] = useState<CheckoutState | null>(null);
  const [idempotencyKey] = useState(() => crypto.randomUUID());
  const [statusChecked, setStatusChecked] = useState(false);
  const [lookupVersion, setLookupVersion] = useState(0);
  const [copied, setCopied] = useState(false);
  const alive = useRef(true);
  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);

  useEffect(() => {
    let current = true;
    setStatusChecked(false);
    void supabase.functions
      .invoke("eva-finance-sale-checkout", {
        body: {
          action: "status_by_contract",
          empresa_id: empresaId,
          contract_id: contractId,
          installment_id: installmentId,
        },
      })
      .then(async ({ data, error: failure }) => {
        if (!current) return;
        if (failure) {
          const { status, code } = await readFunctionRefusal(failure);
          if (current && classifySaleRefusal(status, code) === "no_permission") {
            setRefusal("no_permission");
            return;
          }
          throw new Error("lookup_failed");
        }
        const value = data?.data;
        if (!value) throw new Error("lookup_failed");
        if (value.status === "DRAFT_PREPARED") {
          setResult(null);
          setStatusChecked(true);
          return;
        }
        if (
          typeof value.intentId !== "string" ||
          !["CREATED", "UNKNOWN", "IN_PROGRESS"].includes(value.status)
        )
          throw new Error("invalid_status");
        setResult({
          intentId: value.intentId,
          status:
            value.status === "CREATED" && !approvedCheckoutUrl(value.checkoutUrl)
              ? "UNKNOWN"
              : value.status,
          checkoutUrl: approvedCheckoutUrl(value.checkoutUrl) ? value.checkoutUrl : undefined,
        });
        setStatusChecked(true);
      })
      .catch(() => {
        if (current)
          setError(
            "Não foi possível consultar a emissão anterior. Atualize a consulta antes de emitir uma cobrança.",
          );
      });
    return () => {
      current = false;
    };
  }, [empresaId, contractId, installmentId, lookupVersion]);

  const execute = async (action: "issue" | "reconcile") => {
    if (busy || !statusChecked || (action === "issue" && (!acknowledged || result))) return;
    if (action === "reconcile" && !result?.intentId) return;
    setBusy(true);
    setError("");
    setRefusal(null);
    try {
      const response = await supabase.functions.invoke("eva-finance-sale-checkout", {
        body:
          action === "issue"
            ? {
                action,
                empresa_id: empresaId,
                contract_id: contractId,
                installment_id: installmentId,
                idempotency_key: idempotencyKey,
                acknowledge_external_effect: true,
                reason: "Emissão solicitada pelo operador após conferir o aceite e o rascunho.",
              }
            : {
                action,
                empresa_id: empresaId,
                intent_id: result!.intentId,
                reason: "Consultar o resultado da emissão anterior sem criar nova cobrança.",
              },
      });
      if (!alive.current) return;
      if (response.error && action === "issue") {
        const { status, code } = await readFunctionRefusal(response.error);
        if (!alive.current) return;
        const kind = classifySaleRefusal(status, code);
        if (kind !== "failed") {
          // Refused before any provider call: nothing was charged and the draft stays saved.
          setRefusal(kind);
          return;
        }
      }
      const data = response.data?.data;
      if (
        response.error ||
        typeof data?.intentId !== "string" ||
        !["CREATED", "UNKNOWN", "IN_PROGRESS"].includes(data.status)
      ) {
        setError(
          "A emissão não foi confirmada. Confira a autorização e a liberação financeira. Uma nova tentativa usa a mesma operação, sem duplicar a cobrança.",
        );
        setStatusChecked(false);
        setLookupVersion((value) => value + 1);
        return;
      }
      if (data.status === "CREATED" && !approvedCheckoutUrl(data.checkoutUrl)) {
        setError("O recibo não contém um endereço Asaas aprovado. Solicite reconciliação.");
        setResult({ intentId: data.intentId, status: "UNKNOWN" });
        return;
      }
      setResult({ intentId: data.intentId, status: data.status, checkoutUrl: data.checkoutUrl });
      onChanged();
    } catch {
      if (alive.current) {
        setError(
          "A resposta não chegou. Consulte novamente a mesma operação; não gere outro rascunho.",
        );
        setStatusChecked(false);
        setLookupVersion((value) => value + 1);
      }
    } finally {
      if (alive.current) setBusy(false);
    }
  };

  const copyLink = async () => {
    if (!result?.checkoutUrl) return;
    try {
      await navigator.clipboard.writeText(result.checkoutUrl);
      if (alive.current) setCopied(true);
    } catch {
      if (alive.current) setCopied(false);
    }
  };

  return (
    <section aria-label="Checkout da venda aceita" className="space-y-3 rounded-md border p-3">
      <h4 className="font-medium">Link de pagamento PIX</h4>
      <p className="text-sm text-muted-foreground">
        Usa o cliente, o valor e a parcela já conferidos no rascunho. Gerar o link cria uma cobrança
        real no Asaas. O acesso do cliente só libera depois que o pagamento for confirmado.
      </p>
      {refusal === "not_released" ? (
        <div role="status" className="space-y-2 rounded-md bg-muted/60 p-3 text-sm">
          <p className="font-medium">Pagamento ainda não liberado</p>
          <p>
            O PIX da MobiMedical ainda está sendo ativado pelo financeiro. Nada foi cobrado e o
            rascunho desta venda fica salvo. Avise o cliente que o link chega em breve e volte aqui
            depois da liberação.
          </p>
          <Button variant="outline" disabled={busy} onClick={() => setRefusal(null)}>
            Tentar de novo
          </Button>
        </div>
      ) : refusal === "no_permission" ? (
        <div role="status" className="space-y-2 rounded-md bg-muted/60 p-3 text-sm">
          <p className="font-medium">Sua conta ainda não pode gerar cobrança</p>
          <p>
            Nada foi cobrado. Peça ao seu supervisor ou ao financeiro para gerar o link desta venda.
          </p>
        </div>
      ) : !result ? (
        <>
          <label className="flex items-start gap-2 text-sm">
            <input
              type="checkbox"
              checked={acknowledged}
              disabled={busy}
              onChange={(event) => setAcknowledged(event.target.checked)}
            />
            Autorizo a emissão desta cobrança para o cliente e a oferta do rascunho conferido.
          </label>
          <Button
            disabled={busy || !statusChecked || !acknowledged}
            onClick={() => void execute("issue")}
          >
            {busy ? "Consultando emissão…" : "Gerar link de pagamento PIX"}
          </Button>
        </>
      ) : result.status === "CREATED" ? (
        <div className="space-y-2 text-sm">
          <p>Link gerado. Aguardando o pagamento do cliente.</p>
          <div className="flex flex-wrap gap-2">
            <Button asChild variant="outline">
              <a href={result.checkoutUrl} target="_blank" rel="noopener noreferrer">
                Abrir link de pagamento
              </a>
            </Button>
            <Button variant="ghost" onClick={() => void copyLink()}>
              {copied ? "Link copiado" : "Copiar link"}
            </Button>
          </div>
          <p className="text-muted-foreground">
            Depois do pagamento confirmado, o cliente conclui o cadastro em Minha Saúde e a venda
            entra na sua produção em Vendas.
          </p>
        </div>
      ) : (
        <div className="space-y-2 text-sm">
          <p>A emissão anterior está em verificação. Não crie outra cobrança.</p>
          <Button variant="outline" disabled={busy} onClick={() => void execute("reconcile")}>
            {busy ? "Conferindo recibo…" : "Conferir emissão anterior"}
          </Button>
        </div>
      )}
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
      {!statusChecked && !refusal ? (
        <Button
          variant="outline"
          onClick={() => {
            setError("");
            setLookupVersion((value) => value + 1);
          }}
        >
          Atualizar consulta da cobrança
        </Button>
      ) : null}
    </section>
  );
}

export function NativeSalePreparationSection({
  lead,
  onChanged,
}: {
  lead: Lead;
  onChanged: () => void;
}) {
  const id = useId();
  const [offers, setOffers] = useState<Offer[]>([]);
  const [messages, setMessages] = useState<Message[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [result, setResult] = useState<{
    contractId: string;
    installmentId: string;
    scopeKey: string;
  } | null>(null);
  const scopeKey = `${lead.empresa_id}:${lead.id}:${lead.conversation_id ?? ""}`;
  const currentScope = useRef(scopeKey);
  currentScope.current = scopeKey;
  const scopedResult = result?.scopeKey === scopeKey ? result : null;
  const [offerId, setOfferId] = useState("");
  const [offerMessageId, setOfferMessageId] = useState("");
  const [acceptanceMessageId, setAcceptanceMessageId] = useState("");
  const [identityMessageId, setIdentityMessageId] = useState("");
  const [legalName, setLegalName] = useState(lead.contact_name);
  const [document, setDocument] = useState("");
  const [email, setEmail] = useState(lead.primary_email ?? "");
  const [reviewed, setReviewed] = useState(false);
  const [key, setKey] = useState(() => crypto.randomUUID());
  const [dueDate, setDueDate] = useState(() => businessDatePlusDays(1));

  useEffect(() => {
    let active = true;
    setLoading(true);
    setBusy(false);
    setOffers([]);
    setMessages([]);
    setError("");
    setResult(null);
    setOfferId("");
    setOfferMessageId("");
    setAcceptanceMessageId("");
    setIdentityMessageId("");
    setLegalName(lead.contact_name);
    setDocument("");
    setEmail(lead.primary_email ?? "");
    setReviewed(false);
    setKey(crypto.randomUUID());
    if (!lead.conversation_id) {
      setLoading(false);
      return;
    }
    void Promise.all([
      nativeTable<Offer>("eva_finance_offers")
        .select("id,name,amount_cents,billing_interval,sale_approval")
        .eq("empresa_id", lead.empresa_id)
        .eq("active", true)
        .not("sale_product_id", "is", null)
        .not("sale_approval", "is", null)
        .order("name", { ascending: true })
        .limit(50),
      nativeTable<Message>("messages")
        .select("id,role,content,created_at")
        .eq("conversation_id", lead.conversation_id)
        .order("created_at", { ascending: false })
        .limit(100),
    ])
      .then(([offerResult, messageResult]) => {
        if (!active) return;
        if (offerResult.error || messageResult.error) {
          setError("Não foi possível carregar as ofertas e evidências autorizadas.");
          return;
        }
        setOffers(
          (offerResult.data ?? []).filter(
            (offer) => !!offer.sale_approval?.version && !isComingSoonPlan(offer),
          ),
        );
        setMessages(messageResult.data ?? []);
      })
      .catch(() => {
        if (active) setError("Não foi possível carregar as ofertas e evidências autorizadas.");
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [lead.id, lead.empresa_id, lead.conversation_id, lead.contact_name, lead.primary_email]);

  const offer = offers.find((item) => item.id === offerId);
  const phone = (lead.contact_number ?? "").replace(/\D/g, "");
  const canPrepare =
    !loading &&
    !busy &&
    !result &&
    reviewed &&
    !!offer &&
    !!lead.conversation_id &&
    !!offerMessageId &&
    !!acceptanceMessageId &&
    !!identityMessageId &&
    !!legalName.trim() &&
    /^(?:\d{11}|\d{14})$/.test(document) &&
    !!email.trim() &&
    !!dueDate &&
    /^\d{10,15}$/.test(phone);

  const submit = async () => {
    if (!canPrepare || !offer || !lead.conversation_id) return;
    const submittedScope = scopeKey;
    setBusy(true);
    setError("");
    try {
      const response = await supabase.functions.invoke("eva-finance-sale-preparation", {
        body: {
          action: "prepare",
          empresa_id: lead.empresa_id,
          input: {
            leadId: lead.id,
            conversationId: lead.conversation_id,
            offerId: offer.id,
            expectedApprovalVersion: offer.sale_approval!.version,
            offerMessageId,
            acceptanceMessageId,
            identityMessageId,
            dueDate,
            idempotencyKey: key,
            reason: "Identidade e aceite da oferta conferidos pelo operador na conversa.",
            acceptanceVerified: true,
            identityVerified: true,
            customer: {
              personKind: document.length === 14 ? "company" : "person",
              legalName: legalName.trim(),
              document,
              email: email.trim(),
              phone,
            },
          },
        },
      });
      if (currentScope.current !== submittedScope) return;
      if (response.error) {
        const { status, code } = await readFunctionRefusal(response.error);
        if (currentScope.current !== submittedScope) return;
        if (classifySaleRefusal(status, code) === "no_permission") {
          setError(
            "Sua conta ainda não pode registrar vendas. Peça ao seu supervisor ou ao financeiro para registrar esta venda; nada foi cobrado.",
          );
          return;
        }
      }
      if (
        response.error ||
        response.data?.error ||
        response.data?.data?.status !== "DRAFT_PREPARED"
      ) {
        setError(
          "Rascunho não preparado. Confira a autorização financeira, a oferta vigente e as mensagens selecionadas.",
        );
        return;
      }
      setResult({ ...response.data.data, scopeKey: submittedScope });
      onChanged();
    } catch {
      if (currentScope.current !== submittedScope) return;
      setError(
        "Não foi possível confirmar a preparação. Tente novamente para consultar a mesma operação.",
      );
    } finally {
      if (currentScope.current === submittedScope) setBusy(false);
    }
  };

  const evidenceSelect = (
    label: string,
    value: string,
    change: (value: string) => void,
    role: string,
    suffix: string,
  ) => (
    <label className="grid gap-1 text-sm" htmlFor={`${id}-${suffix}`}>
      {label}
      <select
        id={`${id}-${suffix}`}
        className="rounded-md border bg-background p-2"
        value={value}
        disabled={busy || !!result}
        onChange={(event) => change(event.target.value)}
      >
        <option value="">Selecione a mensagem da conversa</option>
        {messages
          .filter((message) => message.role === role && message.content?.trim())
          .map((message) => (
            <option key={message.id} value={message.id}>
              {new Date(message.created_at).toLocaleString("pt-BR")} —{" "}
              {message.content!.slice(0, 140)}
            </option>
          ))}
      </select>
    </label>
  );

  return (
    <section
      aria-label="Preparação de venda nativa EVA"
      className="space-y-3 rounded-lg border p-4"
    >
      <h3 className="font-semibold">Registrar a venda com checkout</h3>
      <p className="text-sm text-muted-foreground">
        Escolha a oferta que o cliente aceitou e aponte, na conversa, a mensagem da oferta, a do
        aceite e a dos dados. Isso salva um rascunho da venda; ainda não cobra nada.
      </p>
      <NativePreparedSalesRecovery
        key={`${lead.empresa_id}:${lead.id}`}
        empresaId={lead.empresa_id}
        leadId={lead.id}
        onChanged={onChanged}
      />
      {loading ? (
        <p role="status">Carregando ofertas e mensagens…</p>
      ) : !lead.conversation_id ? (
        <p>Vincule uma conversa ao lead para registrar as evidências.</p>
      ) : !offers.length ? (
        <p>Nenhuma oferta possui vínculo comercial aprovado para esta empresa.</p>
      ) : (
        <>
          <label className="grid gap-1 text-sm" htmlFor={`${id}-offer`}>
            Oferta aprovada
            <select
              id={`${id}-offer`}
              className="rounded-md border bg-background p-2"
              value={offerId}
              disabled={busy || !!result}
              onChange={(event) => setOfferId(event.target.value)}
            >
              <option value="">Selecione a oferta</option>
              {offers.map((item) => (
                <option key={item.id} value={item.id}>
                  {item.name} —{" "}
                  {(item.amount_cents / 100).toLocaleString("pt-BR", {
                    style: "currency",
                    currency: "BRL",
                  })}{" "}
                  /{" "}
                  {item.billing_interval === "monthly"
                    ? "mês"
                    : item.billing_interval === "annual"
                      ? "ano"
                      : "único"}
                </option>
              ))}
            </select>
          </label>
          {evidenceSelect(
            "Mensagem da oferta",
            offerMessageId,
            setOfferMessageId,
            "assistant",
            "offered",
          )}
          {evidenceSelect(
            "Mensagem de aceite",
            acceptanceMessageId,
            setAcceptanceMessageId,
            "user",
            "accepted",
          )}
          {evidenceSelect(
            "Mensagem com dados de identidade",
            identityMessageId,
            setIdentityMessageId,
            "user",
            "identity",
          )}
          <div className="grid gap-3 sm:grid-cols-2">
            <label className="grid gap-1 text-sm">
              Nome legal confirmado
              <Input
                value={legalName}
                disabled={busy || !!result}
                onChange={(event) => setLegalName(event.target.value)}
              />
            </label>
            <label className="grid gap-1 text-sm">
              CPF ou CNPJ confirmado
              <Input
                value={document}
                disabled={busy || !!result}
                onChange={(event) => setDocument(event.target.value.replace(/\D/g, ""))}
              />
            </label>
            <label className="grid gap-1 text-sm">
              E-mail confirmado
              <Input
                type="email"
                value={email}
                disabled={busy || !!result}
                onChange={(event) => setEmail(event.target.value)}
              />
            </label>
            <label className="grid gap-1 text-sm">
              Vencimento proposto
              <Input
                type="date"
                value={dueDate}
                disabled={busy || !!result}
                onChange={(event) => setDueDate(event.target.value)}
              />
            </label>
          </div>
          <label className="flex items-start gap-2 text-sm">
            <input
              type="checkbox"
              checked={reviewed}
              disabled={busy || !!result}
              onChange={(event) => setReviewed(event.target.checked)}
            />
            Conferi a identidade e o aceite explícito desta oferta nas mensagens selecionadas.
          </label>
          <Button disabled={!canPrepare} onClick={() => void submit()}>
            {busy ? "Preparando…" : "Preparar rascunho na EVA"}
          </Button>
        </>
      )}
      {error && (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      )}
      {scopedResult && (
        <p role="status" className="text-sm">
          Rascunho preparado na EVA. Contrato {scopedResult.contractId}. Parcela pendente; cobrança
          e benefício ainda não criados.
        </p>
      )}
      {scopedResult ? (
        <NativeSaleCheckoutSection
          key={`${scopeKey}:${scopedResult.contractId}`}
          empresaId={lead.empresa_id}
          contractId={scopedResult.contractId}
          installmentId={scopedResult.installmentId}
          onChanged={onChanged}
        />
      ) : null}
    </section>
  );
}

export function NativePreparedSalesRecovery({
  empresaId,
  leadId,
  onChanged,
}: {
  empresaId: string;
  leadId: string;
  onChanged: () => void;
}) {
  const [rows, setRows] = useState<
    Array<{ contractId: string; installmentId: string; label: string }>
  >([]);
  const [selected, setSelected] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const alive = useRef(true);
  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);
  async function load() {
    if (busy) return;
    setBusy(true);
    setMessage("");
    setSelected("");
    setRows([]);
    try {
      const contracts = await nativeTable<{ id: string; contract_number: string; status: string }>(
        "eva_finance_contracts",
      )
        .select("id,contract_number,status")
        .eq("empresa_id", empresaId)
        .eq("source_lead_id", leadId)
        .eq("legacy_source", "eva_accepted_sale")
        .order("created_at", { ascending: false })
        .limit(10);
      if (contracts.error) throw new Error("contract_read_denied");
      const recovered = await Promise.all(
        (contracts.data ?? [])
          .filter((c) => ["draft", "active"].includes(c.status))
          .map(async (c) => {
            const installments = await nativeTable<{ id: string; installment_number: number }>(
              "eva_finance_installments",
            )
              .select("id,installment_number")
              .eq("empresa_id", empresaId)
              .eq("contract_id", c.id)
              .eq("legacy_source", "eva_accepted_sale")
              .order("installment_number", { ascending: true })
              .limit(10);
            if (installments.error) throw new Error("installment_read_denied");
            return (installments.data ?? []).map((i) => ({
              contractId: c.id,
              installmentId: i.id,
              label: `${c.contract_number} — parcela ${i.installment_number}`,
            }));
          }),
      );
      if (!alive.current) return;
      setRows(recovered.flat());
      if (!recovered.flat().length)
        setMessage("Nenhuma venda anterior autorizada foi encontrada para este cliente.");
    } catch {
      if (alive.current)
        setMessage(
          "Não foi possível consultar as vendas anteriores. Não prepare outra venda para substituir uma emissão incerta.",
        );
    } finally {
      if (alive.current) setBusy(false);
    }
  }
  const row = rows.find((item) => item.installmentId === selected);
  return (
    <div className="space-y-3 rounded-md border p-3">
      <p className="text-sm">
        Já registrou esta venda antes? Retome o rascunho ou o link de pagamento salvo.
      </p>
      <Button variant="outline" disabled={busy} onClick={() => void load()}>
        {busy ? "Consultando vendas…" : "Consultar vendas anteriores"}
      </Button>
      {rows.length ? (
        <label className="grid gap-1 text-sm">
          Venda anterior
          <select
            value={selected}
            onChange={(e) => setSelected(e.target.value)}
            className="rounded-md border bg-background p-2"
          >
            <option value="">Selecione a venda conferida</option>
            {rows.map((item) => (
              <option key={item.installmentId} value={item.installmentId}>
                {item.label}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      {row ? (
        <NativeSaleCheckoutSection
          key={row.installmentId}
          empresaId={empresaId}
          contractId={row.contractId}
          installmentId={row.installmentId}
          onChanged={onChanged}
        />
      ) : null}
      {message ? (
        <p role="status" className="text-sm">
          {message}
        </p>
      ) : null}
    </div>
  );
}
