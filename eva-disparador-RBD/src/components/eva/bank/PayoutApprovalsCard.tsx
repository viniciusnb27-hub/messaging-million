import { useRef, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { GlassCard } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  approvePayout,
  bankKindLabel,
  bankResponseLabel,
  type ChargeResolution,
  chargeReviewLabel,
  environmentLabel,
  fetchChargeReviews,
  fetchPayoutAttention,
  fetchPendingPayouts,
  parkedReasonLabel,
  type ParkedPayout,
  type PayoutResolution,
  registerPersonWallet,
  reopenPayout,
  resolveChargeReview,
  resolveErrorLabel,
  resolvePayout,
  type SourceAccount,
  validateApprovalReason,
  validateExternalId,
} from "@/lib/eva/bank";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";

type ResolveChoice<R extends string> = {
  value: R;
  label: string;
  needsId: boolean;
  /** Frase que a pessoa precisa marcar antes de confirmar; o banco também recusa sem ela. */
  confirmation?: string;
};

/** Escolha, número e motivo de uma resolução. Quem pode de fato é decidido no banco. */
function ResolveForm<R extends string>({
  itemId,
  choices,
  idLabel,
  knownId,
  pending,
  onConfirm,
}: {
  itemId: string;
  choices: ResolveChoice<R>[];
  idLabel: string;
  knownId: string | null;
  pending: boolean;
  onConfirm: (input: {
    resolution: R;
    reason: string;
    externalId: string;
    confirmed: boolean;
  }) => void;
}) {
  const [choice, setChoice] = useState<ResolveChoice<R> | null>(null);
  const [reason, setReason] = useState("");
  const [externalId, setExternalId] = useState(knownId ?? "");
  const [confirmed, setConfirmed] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);

  const confirm = () => {
    if (!choice) return;
    const issue =
      (choice.needsId ? validateExternalId(externalId) : null) ??
      validateApprovalReason(reason) ??
      (choice.confirmation && !confirmed ? "Marque a confirmação para continuar." : null);
    setProblem(issue);
    if (!issue) onConfirm({ resolution: choice.value, reason, externalId, confirmed });
  };

  return (
    <div className="space-y-2">
      <div className="flex flex-wrap gap-2">
        {choices.map((item) => (
          <Button
            key={item.value}
            size="sm"
            variant={choice?.value === item.value ? "default" : "outline"}
            aria-pressed={choice?.value === item.value}
            onClick={() => {
              setChoice(item);
              setConfirmed(false);
              setProblem(null);
            }}
          >
            {item.label}
          </Button>
        ))}
      </div>
      {choice ? (
        <div className="space-y-2">
          <p className="text-sm text-muted-foreground">
            Confira no banco antes de confirmar. Esta decisão não se desfaz, e nada é reenviado.
          </p>
          {choice.needsId ? (
            <div className="space-y-1">
              <Label htmlFor={`resolve-id-${itemId}`}>{idLabel}</Label>
              <Input
                id={`resolve-id-${itemId}`}
                value={externalId}
                maxLength={255}
                onChange={(event) => setExternalId(event.target.value)}
              />
            </div>
          ) : null}
          <div className="space-y-1">
            <Label htmlFor={`resolve-reason-${itemId}`}>Motivo da decisão</Label>
            <Textarea
              id={`resolve-reason-${itemId}`}
              value={reason}
              maxLength={500}
              onChange={(event) => setReason(event.target.value)}
            />
          </div>
          {choice.confirmation ? (
            <div className="flex items-start gap-2">
              <Checkbox
                id={`resolve-confirm-${itemId}`}
                checked={confirmed}
                onCheckedChange={(value) => setConfirmed(value === true)}
              />
              <Label htmlFor={`resolve-confirm-${itemId}`}>{choice.confirmation}</Label>
            </div>
          ) : null}
          {problem ? (
            <p role="alert" className="text-sm text-destructive">
              {problem}
            </p>
          ) : null}
          <Button size="sm" disabled={pending} onClick={confirm}>
            Confirmar decisão
          </Button>
        </div>
      ) : null}
    </div>
  );
}

function ReadFailure({ title, onRetry }: { title: string; onRetry: () => void }) {
  return (
    <div className="mt-4 space-y-2 border-t border-border/60 pt-4">
      <p className="text-sm text-muted-foreground">{title}</p>
      <Button size="sm" variant="outline" onClick={onRetry}>
        Tentar novamente
      </Button>
    </div>
  );
}

const BANK_OUTCOME_CONFIRMATION =
  "Conferi no banco: esta transferência não saiu e não vai ser concluída.";

const payoutChoices = (needsConfirmation: boolean): ResolveChoice<PayoutResolution>[] => [
  { value: "paid", label: "O dinheiro saiu", needsId: true },
  {
    value: "failed",
    label: "O dinheiro não saiu",
    needsId: false,
    ...(needsConfirmation ? { confirmation: BANK_OUTCOME_CONFIRMATION } : {}),
  },
];

const REOPEN = "reopen";

/** Carteira em cada conta ativa da empresa, mais devolver a ordem para nova aprovação. */
function parkedChoices(sources: SourceAccount[]): ResolveChoice<string>[] {
  return [
    ...sources.map((source, index) => ({
      value: String(index),
      label:
        sources.length > 1
          ? `Registrar carteira (${environmentLabel(source.environment)})`
          : "Registrar carteira",
      needsId: true,
    })),
    { value: REOPEN, label: "Devolver como nova ordem", needsId: false },
  ];
}

const reopenChoices = (needsConfirmation: boolean): ResolveChoice<string>[] => [
  {
    value: REOPEN,
    label: "Abrir nova ordem",
    needsId: false,
    ...(needsConfirmation ? { confirmation: BANK_OUTCOME_CONFIRMATION } : {}),
  },
];

/** Enquanto o banco pode concluir a ordem antiga, ninguém abre outra: a data vem do banco de dados. */
const keyStillOpen = (keyOpenUntil: string | null) =>
  keyOpenUntil !== null && Date.parse(keyOpenUntil) > Date.now();

const CHARGE_CHOICES: ResolveChoice<ChargeResolution>[] = [
  { value: "OPEN", label: "A cobrança existe", needsId: true },
  { value: "FAILED", label: "A cobrança não existe", needsId: false },
];

type ParkedAction = {
  item: ParkedPayout;
  resolution: string;
  reason: string;
  externalId: string;
};

/** Ordens travadas à espera de pessoa, aprovadas paradas e falhas com a comissão ainda devida. */
function PayoutAttentionSection({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const queryKey = ["eva-payout-attention", empresaId];
  const attention = useQuery({
    queryKey,
    queryFn: () => fetchPayoutAttention(empresaId),
    retry: false,
  });
  const [message, setMessage] = useState<string | null>(null);

  const resolve = useMutation({
    mutationFn: resolvePayout,
    onSuccess: (_data, input) => {
      setMessage(
        input.resolution === "paid"
          ? "Pagamento registrado como feito."
          : "Pagamento registrado como não feito. Nada foi reenviado.",
      );
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: (error) => setMessage(resolveErrorLabel(error)),
  });

  const reopen = useMutation({
    mutationFn: reopenPayout,
    onSuccess: () => {
      setMessage("Nova ordem aberta. Ela precisa de aprovação.");
      void queryClient.invalidateQueries({ queryKey });
      void queryClient.invalidateQueries({ queryKey: ["eva-payout-pending", empresaId] });
    },
    onError: (error) => setMessage(resolveErrorLabel(error)),
  });

  const sourceAccounts = attention.data?.sourceAccounts ?? [];
  const wallet = useMutation({
    mutationFn: registerPersonWallet,
    onSuccess: () => {
      setMessage("Carteira registrada e conta ativada.");
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: (error) => setMessage(resolveErrorLabel(error)),
  });

  const settleParked = ({ item, resolution, reason, externalId }: ParkedAction) => {
    setMessage(null);
    const source = sourceAccounts[Number(resolution)];
    if (resolution === REOPEN || !source) {
      reopen.mutate({ id: item.id, reason, confirmed: false });
      return;
    }
    wallet.mutate({
      empresaId,
      userId: item.beneficiaryUserId,
      account: source,
      walletId: externalId,
      reason,
    });
  };

  if (attention.isError) {
    return (
      <ReadFailure
        title="Não foi possível ler os pagamentos travados."
        onRetry={() => void attention.refetch()}
      />
    );
  }
  const stuck = attention.data?.stuck ?? [];
  const parked = attention.data?.parked ?? [];
  const failed = attention.data?.failed ?? [];
  if (stuck.length === 0 && parked.length === 0 && failed.length === 0 && !message) return null;

  return (
    <div className="mt-4 space-y-4 border-t border-border/60 pt-4">
      {message ? (
        <p role="status" className="text-sm">
          {message}
        </p>
      ) : null}
      {stuck.length > 0 ? (
        <section className="space-y-2">
          <h3 className="text-base font-semibold">Pagamentos travados</h3>
          <p className="text-sm text-muted-foreground">
            O banco não deu uma resposta segura. Só uma pessoa da Diretoria decide, depois de
            conferir o extrato.
          </p>
          <ul className="divide-y divide-border/60">
            {stuck.map((item) => (
              <li key={item.id} className="space-y-2 py-3 text-sm">
                <p className="font-medium">
                  {item.beneficiaryName} · {formatMoneyCents(item.amountCents)}
                </p>
                <p className="text-muted-foreground">
                  {bankKindLabel(item.kind)} · {formatDateBR(item.createdAt)}
                </p>
                <p>{item.failureReason}</p>
                <p className="text-muted-foreground">
                  Última resposta do banco: {bankResponseLabel(item.providerStatus)}
                </p>
                {item.idempotencyKey ? (
                  <p className="break-all text-muted-foreground">
                    Referência no banco: {item.idempotencyKey}
                  </p>
                ) : null}
                {item.ownPayout ? (
                  <p className="text-muted-foreground">
                    Este pagamento é seu: outra pessoa da Diretoria precisa decidir.
                  </p>
                ) : (
                  <ResolveForm
                    itemId={item.id}
                    choices={payoutChoices(item.failedNeedsConfirmation)}
                    idLabel="Número do lançamento no banco"
                    knownId={item.providerPayoutId}
                    pending={resolve.isPending}
                    onConfirm={(input) => {
                      setMessage(null);
                      resolve.mutate({ id: item.id, ...input });
                    }}
                  />
                )}
              </li>
            ))}
          </ul>
        </section>
      ) : null}
      {parked.length > 0 ? (
        <section className="space-y-2">
          <h3 className="text-base font-semibold">Pagamentos aprovados parados</h3>
          <p className="text-sm text-muted-foreground">
            Nada foi enviado. O pagamento sai sozinho quando a conta do vendedor ficar ativa; se a
            conta mudou, devolva como nova ordem para aprovar de novo.
          </p>
          <ul className="divide-y divide-border/60">
            {parked.map((item) => (
              <li key={item.id} className="space-y-2 py-3 text-sm">
                <p className="font-medium">
                  {item.beneficiaryName} · {formatMoneyCents(item.amountCents)}
                </p>
                <p className="text-muted-foreground">
                  {bankKindLabel(item.kind)} · {formatDateBR(item.createdAt)}
                </p>
                <p>{parkedReasonLabel(item.parkedReason)}</p>
                {item.ownPayout ? (
                  <p className="text-muted-foreground">
                    Este pagamento é seu: outra pessoa da Diretoria precisa decidir.
                  </p>
                ) : (
                  <ResolveForm
                    itemId={item.id}
                    choices={parkedChoices(sourceAccounts)}
                    idLabel="Número da carteira no banco"
                    knownId={null}
                    pending={reopen.isPending || wallet.isPending}
                    onConfirm={(input) => settleParked({ item, ...input })}
                  />
                )}
              </li>
            ))}
          </ul>
        </section>
      ) : null}
      {failed.length > 0 ? (
        <section className="space-y-2">
          <h3 className="text-base font-semibold">Pagamentos que falharam</h3>
          <p className="text-sm text-muted-foreground">
            A comissão continua devida. A nova ordem tem outra referência no banco e precisa de
            aprovação.
          </p>
          <ul className="divide-y divide-border/60">
            {failed.map((item) => (
              <li key={item.id} className="space-y-2 py-3 text-sm">
                <p className="font-medium">
                  {item.beneficiaryName} · {formatMoneyCents(item.amountCents)}
                </p>
                <p className="text-muted-foreground">
                  {bankKindLabel(item.kind)} · {formatDateBR(item.createdAt)}
                </p>
                <p>{item.failureReason}</p>
                <p className="text-muted-foreground">
                  Última resposta do banco: {bankResponseLabel(item.providerStatus)}
                </p>
                {item.ownPayout ? (
                  <p className="text-muted-foreground">
                    Este pagamento é seu: outra pessoa da Diretoria precisa decidir.
                  </p>
                ) : keyStillOpen(item.keyOpenUntil) ? (
                  <p className="text-muted-foreground">
                    O banco ainda pode concluir a ordem antiga. A nova ordem fica disponível depois
                    de {formatDateBR(item.keyOpenUntil)}.
                  </p>
                ) : (
                  <ResolveForm
                    itemId={item.id}
                    choices={reopenChoices(item.keyOpenUntil !== null)}
                    idLabel=""
                    knownId={null}
                    pending={reopen.isPending}
                    onConfirm={({ reason, confirmed }) => {
                      setMessage(null);
                      reopen.mutate({ id: item.id, reason, confirmed });
                    }}
                  />
                )}
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </div>
  );
}

/** Cobranças em conferência: o envio pode ter criado a cobrança. Aparecem mesmo com a flag desligada. */
function ChargeReviewSection({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const queryKey = ["eva-gateway-charge-review", empresaId];
  const reviews = useQuery({
    queryKey,
    queryFn: () => fetchChargeReviews(empresaId),
    retry: false,
  });
  const [message, setMessage] = useState<string | null>(null);

  const resolve = useMutation({
    mutationFn: resolveChargeReview,
    onSuccess: (_data, input) => {
      setMessage(
        input.resolution === "OPEN"
          ? "Cobrança conferida: ela volta a ser acompanhada."
          : "Cobrança encerrada. Nada foi reenviado.",
      );
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: (error) => setMessage(resolveErrorLabel(error)),
  });

  if (reviews.isError) {
    return (
      <ReadFailure
        title="Não foi possível ler as cobranças em conferência."
        onRetry={() => void reviews.refetch()}
      />
    );
  }
  const items = reviews.data ?? [];
  if (items.length === 0 && !message) return null;

  return (
    <div className="mt-4 space-y-2 border-t border-border/60 pt-4">
      {message ? (
        <p role="status" className="text-sm">
          {message}
        </p>
      ) : null}
      {items.length > 0 ? (
        <section className="space-y-2">
          <h3 className="text-base font-semibold">Cobranças em conferência</h3>
          <p className="text-sm text-muted-foreground">
            Confira no provedor se a cobrança existe. Uma cobrança nunca é enviada de novo.
          </p>
          <ul className="divide-y divide-border/60">
            {items.map((item) => (
              <li key={item.id} className="space-y-2 py-3 text-sm">
                <p className="font-medium">
                  {formatMoneyCents(item.amountCents)} · vence em {formatDateBR(item.dueDate)}
                </p>
                <p>{chargeReviewLabel(item.reviewReason)}</p>
                <p className="break-all text-muted-foreground">
                  Referência no provedor: {item.externalReference}
                </p>
                <ResolveForm
                  itemId={item.id}
                  choices={CHARGE_CHOICES}
                  idLabel="Número da cobrança no provedor"
                  knownId={item.externalChargeId}
                  pending={resolve.isPending}
                  onConfirm={(input) => {
                    setMessage(null);
                    resolve.mutate({ id: item.id, ...input });
                  }}
                />
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </div>
  );
}

/**
 * Pagamentos de comissão pendentes (flag eva.bank_payouts). Qualquer C-Level aprova, com motivo;
 * quem pode de fato é decidido no banco. Sem permissão, a leitura falha e o cartão some.
 *
 * Com a flag desligada não há o que aprovar, mas o que já ficou aberto continua com saída: o cartão
 * aparece só enquanto houver item, e continua aberto para mostrar o resultado da última decisão.
 */
export function PayoutApprovalsCard({
  empresaId,
  flagEnabled = true,
}: {
  empresaId: string;
  flagEnabled?: boolean;
}) {
  const queryClient = useQueryClient();
  const queryKey = ["eva-payout-pending", empresaId];
  const list = useQuery({
    queryKey,
    queryFn: () => fetchPendingPayouts(empresaId),
    retry: false,
    enabled: flagEnabled,
  });
  const attention = useQuery({
    queryKey: ["eva-payout-attention", empresaId],
    queryFn: () => fetchPayoutAttention(empresaId),
    retry: false,
    enabled: !flagEnabled,
  });
  const reviews = useQuery({
    queryKey: ["eva-gateway-charge-review", empresaId],
    queryFn: () => fetchChargeReviews(empresaId),
    retry: false,
    enabled: !flagEnabled,
  });
  const hadOpenItems = useRef(false);
  const [openId, setOpenId] = useState<string | null>(null);
  const [reason, setReason] = useState("");
  const [message, setMessage] = useState<string | null>(null);

  const approve = useMutation({
    mutationFn: (id: string) => approvePayout(id, reason),
    onSuccess: () => {
      setOpenId(null);
      setReason("");
      setMessage("Pagamento aprovado.");
      void queryClient.invalidateQueries({ queryKey });
    },
    onError: () => setMessage("Não foi possível aprovar agora. Tente de novo."),
  });

  if (
    (attention.data?.stuck.length ?? 0) +
      (attention.data?.parked.length ?? 0) +
      (attention.data?.failed.length ?? 0) +
      (reviews.data?.length ?? 0) >
    0
  ) {
    hadOpenItems.current = true;
  }
  if (!flagEnabled) {
    if (!hadOpenItems.current) return null;
    return (
      <GlassCard className="p-5 md:p-6">
        <h2 className="text-lg font-semibold">Pagamentos e cobranças em aberto</h2>
        <p className="text-sm text-muted-foreground">
          O pagamento pelo banco está desligado, mas estes itens ainda precisam de uma decisão.
        </p>
        <PayoutAttentionSection empresaId={empresaId} />
        <ChargeReviewSection empresaId={empresaId} />
      </GlassCard>
    );
  }

  if (list.isError) return null;
  const items = list.data ?? [];

  const confirm = (id: string) => {
    const problem = validateApprovalReason(reason);
    if (problem) {
      setMessage(problem);
      return;
    }
    setMessage(null);
    approve.mutate(id);
  };

  return (
    <GlassCard className="p-5 md:p-6">
      <h2 className="text-lg font-semibold">Pagamentos de comissão para aprovar</h2>
      <p className="text-sm text-muted-foreground">
        Qualquer pessoa da Diretoria pode aprovar. O motivo fica registrado.
      </p>
      {message ? (
        <p role="status" className="mt-3 text-sm">
          {message}
        </p>
      ) : null}
      {list.isLoading ? (
        <div className="mt-3 h-10 animate-pulse rounded-lg bg-muted" aria-label="Carregando" />
      ) : items.length === 0 ? (
        <p className="mt-3 text-sm text-muted-foreground">Nenhum pagamento esperando aprovação.</p>
      ) : (
        <ul className="mt-3 divide-y divide-border/60">
          {items.map((item) => (
            <li key={item.id} className="space-y-3 py-3">
              <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
                <div className="flex-1 text-sm">
                  <p className="font-medium">
                    {item.beneficiaryName} · {formatMoneyCents(item.amountCents)}
                  </p>
                  <p className="text-muted-foreground">
                    {bankKindLabel(item.kind)} · {formatDateBR(item.createdAt)}
                  </p>
                </div>
                <Button
                  size="sm"
                  variant="outline"
                  onClick={() => {
                    setOpenId(openId === item.id ? null : item.id);
                    setReason("");
                    setMessage(null);
                  }}
                >
                  {openId === item.id ? "Cancelar" : "Aprovar"}
                </Button>
              </div>
              {openId === item.id ? (
                <div className="space-y-2">
                  <Label htmlFor={`payout-reason-${item.id}`}>Motivo da aprovação</Label>
                  <Textarea
                    id={`payout-reason-${item.id}`}
                    value={reason}
                    onChange={(event) => setReason(event.target.value)}
                  />
                  <Button size="sm" disabled={approve.isPending} onClick={() => confirm(item.id)}>
                    Confirmar aprovação
                  </Button>
                </div>
              ) : null}
            </li>
          ))}
        </ul>
      )}
      {list.isSuccess ? (
        <>
          <PayoutAttentionSection empresaId={empresaId} />
          <ChargeReviewSection empresaId={empresaId} />
        </>
      ) : null}
    </GlassCard>
  );
}
