import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { LoadingState, ErrorDataState } from "@/components/eva/ds";
import { Textarea } from "@/components/ui/textarea";
import {
  fetchGoogleReviews,
  googleActionMessage,
  googleErrorText,
  replyGoogleReview,
  type GoogleReview,
} from "@/lib/eva/mobipedidos-google-business";

const REPLY_LABEL: Record<GoogleReview["reply_status"], string> = {
  none: "Sem resposta",
  pending: "Envio pendente",
  sent: "Respondida",
  failed: "Falhou",
};
const REPLY_TONE = {
  none: "warning",
  pending: "neutral",
  sent: "success",
  failed: "danger",
} as const;

const stars = (rating: number) => "★".repeat(rating) + "☆".repeat(5 - rating);
const formatDay = (iso: string) => new Date(iso).toLocaleDateString("pt-BR");

function ReviewItem({ review, onDone }: { review: GoogleReview; onDone: () => void }) {
  const [text, setText] = useState(review.reply_text ?? "");
  const send = useMutation({
    mutationFn: () => replyGoogleReview(review.id, text.trim()),
    onSuccess: () => {
      toast.success("Resposta registrada. O envio ao Google é feito na próxima sincronização.");
      onDone();
    },
    onError: (error) => toast.error(googleActionMessage(error)),
  });
  const canReply = review.source === "google" && review.reply_status !== "sent";
  return (
    <li
      className="space-y-3 border-t border-border/55 py-4 first:border-t-0"
      data-testid="google-review"
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <p className="text-sm font-semibold">
            <span aria-label={`${review.rating} de 5 estrelas`}>{stars(review.rating)}</span>{" "}
            {review.reviewer_name ?? "Cliente do Google"}
          </p>
          <p className="text-xs text-muted-foreground">{formatDay(review.reviewed_at)}</p>
        </div>
        <StatusBadge tone={REPLY_TONE[review.reply_status]}>
          {REPLY_LABEL[review.reply_status]}
        </StatusBadge>
      </div>
      {review.comment ? <p className="text-sm">{review.comment}</p> : null}
      {review.reply_status === "failed" && review.reply_error_code ? (
        <p className="text-sm text-destructive">{googleErrorText(review.reply_error_code)}</p>
      ) : null}
      {review.reply_status === "sent" && review.reply_text ? (
        <p className="rounded-xl bg-muted/40 p-3 text-sm">{review.reply_text}</p>
      ) : null}
      {canReply ? (
        <form
          className="space-y-2"
          onSubmit={(event) => {
            event.preventDefault();
            if (text.trim()) send.mutate();
          }}
        >
          <Textarea
            value={text}
            onChange={(event) => setText(event.target.value)}
            maxLength={4000}
            rows={3}
            placeholder="Escreva a resposta pública para o cliente"
            aria-label="Resposta à avaliação"
          />
          <Button
            className="min-h-11"
            type="submit"
            size="sm"
            disabled={send.isPending || !text.trim()}
          >
            {review.reply_status === "pending" ? "Atualizar resposta" : "Responder"}
          </Button>
        </form>
      ) : null}
    </li>
  );
}

export function GoogleBusinessReviews({ restaurantId }: { restaurantId: string }) {
  const client = useQueryClient();
  const [onlyOpen, setOnlyOpen] = useState(true);
  const key = ["eva-google-business", "reviews", restaurantId, onlyOpen] as const;
  const query = useQuery({
    queryKey: key,
    queryFn: () => fetchGoogleReviews(restaurantId, onlyOpen ? "unanswered" : "all"),
  });
  const refresh = () => {
    void client.invalidateQueries({ queryKey: ["eva-google-business"] });
  };
  return (
    <GlassCard className="min-w-0 space-y-3 p-5" data-testid="google-business-reviews">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h3 className="text-base font-semibold">Avaliações do Google</h3>
        <Button
          className="min-h-11"
          type="button"
          size="sm"
          variant="outline"
          onClick={() => setOnlyOpen((v) => !v)}
        >
          {onlyOpen ? "Ver todas" : "Ver só sem resposta"}
        </Button>
      </div>
      {query.isLoading ? <LoadingState rows={1} label="Carregando avaliações" /> : null}
      {query.isError ? <ErrorDataState compact onRetry={() => void query.refetch()} /> : null}
      {query.data && query.data.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          {onlyOpen ? "Nenhuma avaliação sem resposta." : "Nenhuma avaliação lida ainda."}
        </p>
      ) : null}
      <ul>
        {(query.data ?? []).map((review) => (
          <ReviewItem key={review.id} review={review} onDone={refresh} />
        ))}
      </ul>
    </GlassCard>
  );
}
