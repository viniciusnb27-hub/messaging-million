import { useEffect, useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Star } from "lucide-react";
import { StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Textarea } from "@/components/ui/textarea";
import {
  EmptyDataState,
  ErrorDataState,
  LoadingState,
  ResponsiveTable,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import {
  IntegrationStateBar,
  type IntegrationState,
} from "@/components/eva/integrations/IntegrationStateBar";
import { useMobiPedidosStores } from "@/lib/eva/mobipedidos-backoffice";
import { IFOOD_REVIEWS_FLAG, useOdFlag, useSetOdFlag } from "@/lib/eva/mobipedidos-od-pedidos";
import { fetchIfoodReviews, replyIfoodReview, type IfoodReview } from "./data";

const REPLY_MAX = 1000;
const REPLY_STATE: Record<
  string,
  { label: string; tone: "success" | "warning" | "danger" | "neutral" }
> = {
  none: { label: "Sem resposta", tone: "neutral" },
  queued: { label: "Na fila", tone: "warning" },
  sent: { label: "Respondida", tone: "success" },
  failed: { label: "Falhou", tone: "danger" },
};

/** Esconde e-mail, telefone e CPF/CNPJ que o cliente escreveu no comentário. */
export function maskComment(text: string | null): string {
  if (!text) return "Sem comentário";
  return text
    .replace(/[\w.+-]+@[\w-]+(\.[\w-]+)+/g, "[e-mail oculto]")
    .replace(/\d{3}\.?\d{3}\.?\d{3}-?\d{2}/g, "[documento oculto]")
    .replace(/\+?\d[\d\s().-]{8,}\d/g, "[telefone oculto]");
}

/** Data válida no fuso da loja; valor ausente ou inválido não quebra a tela. */
function formatDate(value: string | null) {
  if (!value) return "Sem data";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "Sem data";
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(date);
}

/** Data mais recente entre as avaliações lidas (ou null). */
function latestReview(reviews: IfoodReview[]): string | null {
  const times = reviews
    .map((r) => (r.reviewed_at ? new Date(r.reviewed_at).getTime() : Number.NaN))
    .filter((t) => !Number.isNaN(t));
  return times.length > 0 ? new Date(Math.max(...times)).toISOString() : null;
}

/** Junta empresa, conexão da loja e busca da loja em UM estado para o dono. */
export function ifoodReviewsStatus(input: {
  flagOn: boolean | null;
  readFailed: boolean;
  connected: boolean | null;
  storeEnabled: boolean | null;
  lastReviewAt: string | null;
}): { state: IntegrationState; detail: string | null; lastActivity: string | null } {
  const { flagOn, readFailed, connected, storeEnabled } = input;
  if (flagOn === false)
    return {
      state: "off",
      detail: "Ligue a busca para começar a ler as avaliações do iFood.",
      lastActivity: null,
    };
  if (readFailed)
    return {
      state: "needs_setup",
      detail: "Não consegui ler esta loja agora. Tente de novo em instantes.",
      lastActivity: null,
    };
  if (connected === false)
    return {
      state: "needs_setup",
      detail: "Falta conectar esta loja ao iFood. Sem isso nenhuma avaliação chega.",
      lastActivity: null,
    };
  if (storeEnabled === false)
    return {
      state: "needs_setup",
      detail: "A loja está conectada, mas a busca desta loja está desligada.",
      lastActivity: null,
    };
  if (connected === null || storeEnabled === null)
    return { state: flagOn ? "needs_setup" : "off", detail: null, lastActivity: null };
  return {
    state: "working",
    detail: null,
    lastActivity: input.lastReviewAt ? formatDate(input.lastReviewAt) : "nenhuma avaliação ainda",
  };
}

function buildColumns(onReply: (review: IfoodReview) => void): ResponsiveColumn<IfoodReview>[] {
  return [
    {
      key: "rating",
      header: "Nota",
      primary: true,
      cell: (r) => (
        <span className="inline-flex items-center gap-1">
          <Star className="size-4 text-warning" aria-hidden="true" />
          <span>{r.rating} de 5</span>
        </span>
      ),
    },
    { key: "date", header: "Data", cell: (r) => formatDate(r.reviewed_at) },
    {
      key: "comment",
      header: "Comentário",
      className: "max-w-md whitespace-normal break-words",
      cell: (r) => (
        <span className="block truncate md:whitespace-normal">{maskComment(r.comment)}</span>
      ),
    },
    {
      key: "state",
      header: "Resposta",
      cell: (r) => {
        const state = REPLY_STATE[r.reply_state] ?? REPLY_STATE.none;
        return <StatusBadge tone={state.tone}>{state.label}</StatusBadge>;
      },
    },
    {
      key: "action",
      header: "Ação",
      cell: (r) =>
        r.reply_state === "none" || r.reply_state === "failed" ? (
          <Button
            variant="outline"
            className="min-h-11"
            aria-label={`Responder avaliação de ${r.rating} de 5 de ${formatDate(r.reviewed_at)}`}
            onClick={() => onReply(r)}
          >
            Responder
          </Button>
        ) : null,
    },
  ];
}

export default function IfoodReviewsPanel({ empresaId }: { empresaId?: string } = {}) {
  const stores = useMobiPedidosStores({ limit: 50 });
  const items = useMemo(() => stores.data?.items ?? [], [stores.data]);
  const [storeId, setStoreId] = useState<string>("");
  useEffect(() => {
    if (!storeId && items.length > 0) setStoreId(items[0].restaurant_id);
  }, [items, storeId]);

  const flag = useOdFlag(empresaId ?? "", IFOOD_REVIEWS_FLAG);
  const setFlag = useSetOdFlag(empresaId ?? "", IFOOD_REVIEWS_FLAG, "Avaliações iFood");
  const client = useQueryClient();
  const [replying, setReplying] = useState<IfoodReview | null>(null);
  const [replyText, setReplyText] = useState("");
  const send = useMutation({
    mutationFn: ({ id, text }: { id: string; text: string }) => replyIfoodReview(id, text),
    onSuccess: () => {
      toast.success("Resposta na fila para envio.");
      setReplying(null);
      setReplyText("");
      void client.invalidateQueries({ queryKey: ["ifood-reviews", storeId] });
    },
    onError: () => toast.error("Não foi possível enviar a resposta. Tente de novo."),
  });
  async function toggle(next: boolean) {
    try {
      await setFlag.mutateAsync(next);
      toast.success(next ? "Busca de avaliações ligada." : "Busca de avaliações desligada.");
    } catch {
      toast.error("Não foi possível mudar a busca de avaliações. Tente de novo.");
    }
  }

  const reviews = useQuery({
    queryKey: ["ifood-reviews", storeId],
    queryFn: () => fetchIfoodReviews(storeId),
    enabled: Boolean(storeId),
    staleTime: 30_000,
    retry: false,
  });

  if (stores.isLoading) return <LoadingState rows={2} />;
  if (stores.error) {
    return <ErrorDataState onRetry={() => void stores.refetch()} />;
  }
  if (items.length === 0) {
    return (
      <EmptyDataState
        title="Nenhuma loja encontrada"
        description="Quando houver lojas no MobiPedidos, as avaliações do iFood aparecem aqui."
      />
    );
  }

  const data = reviews.data;
  const readFailed = Boolean(reviews.error);
  const flagReady = !flag.isLoading && !flag.isError;
  const status = ifoodReviewsStatus({
    flagOn: empresaId ? (flagReady ? flag.data === true : null) : null,
    readFailed,
    connected: data?.connected ?? null,
    storeEnabled: data?.enabled ?? null,
    lastReviewAt: latestReview(data?.reviews ?? []),
  });
  const switchDisabled = flag.isLoading || flag.isError || setFlag.isPending;

  return (
    <section className="min-w-0 space-y-5" aria-label="Avaliações iFood">
      <div className="space-y-1 text-sm">
        <label htmlFor="ifood-reviews-store" className="text-muted-foreground">
          Loja
        </label>
        <Select value={storeId} onValueChange={setStoreId}>
          <SelectTrigger id="ifood-reviews-store" className="min-h-11 w-full">
            <SelectValue placeholder="Escolha uma loja" />
          </SelectTrigger>
          <SelectContent>
            {items.map((store) => (
              <SelectItem key={store.restaurant_id} value={store.restaurant_id}>
                {store.name}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>

      <IntegrationStateBar
        title="Avaliações iFood"
        description="Lê as avaliações do iFood desta loja e deixa você responder."
        state={status.state}
        detail={status.detail}
        lastActivity={status.lastActivity}
        enabled={empresaId && flagReady ? flag.data === true : null}
        switchBusy={switchDisabled}
        onToggle={(next) => void toggle(next)}
        switchName="a busca de avaliações do iFood nesta empresa"
        turnOffTitle="Desligar a busca de avaliações?"
        turnOffDescription="A empresa deixa de buscar e de responder avaliações do iFood. As avaliações já salvas continuam na lista."
      />

      {reviews.isLoading ? (
        <LoadingState rows={2} label="Carregando avaliações" />
      ) : readFailed ? (
        <ErrorDataState compact onRetry={() => void reviews.refetch()} />
      ) : (
        <ResponsiveTable
          caption="Últimas avaliações do iFood"
          columns={buildColumns((review) => {
            setReplying(review);
            setReplyText("");
          })}
          rows={data?.reviews ?? []}
          getRowKey={(r) => r.id}
          empty={
            <EmptyDataState
              title="Sem avaliações"
              description="Quando o iFood trouxer avaliações desta loja, elas aparecem aqui."
            />
          }
        />
      )}

      <Dialog
        open={replying !== null}
        onOpenChange={(open) => {
          if (!open && !send.isPending) {
            setReplying(null);
            setReplyText("");
          }
        }}
      >
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-lg">
          <DialogHeader>
            <DialogTitle>Responder avaliação</DialogTitle>
            <DialogDescription>
              {replying
                ? `Nota ${replying.rating} de 5 em ${formatDate(replying.reviewed_at)}. ${maskComment(replying.comment)}`
                : ""}
            </DialogDescription>
          </DialogHeader>
          <div className="space-y-1 text-sm">
            <label htmlFor="ifood-reply-text" className="text-muted-foreground">
              Sua resposta
            </label>
            <Textarea
              id="ifood-reply-text"
              autoFocus
              className="min-h-28"
              maxLength={REPLY_MAX}
              value={replyText}
              onChange={(event) => setReplyText(event.target.value)}
            />
            <p className="text-right text-xs text-muted-foreground" aria-live="polite">
              {replyText.length}/{REPLY_MAX}
            </p>
          </div>
          <DialogFooter className="gap-2">
            <Button
              variant="outline"
              className="min-h-11"
              disabled={send.isPending}
              onClick={() => {
                setReplying(null);
                setReplyText("");
              }}
            >
              Cancelar
            </Button>
            <Button
              className="min-h-11"
              disabled={send.isPending || replyText.trim().length === 0 || !replying}
              onClick={() => replying && send.mutate({ id: replying.id, text: replyText.trim() })}
            >
              Enviar resposta
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </section>
  );
}
