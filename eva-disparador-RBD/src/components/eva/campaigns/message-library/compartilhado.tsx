import { StatusBadge } from "@/components/eva";
import { selosDaPeca, type PecaRow } from "@/lib/eva/campaigns/message-library";

export function SelosPeca({ peca, vencedora }: { peca: PecaRow; vencedora: boolean }) {
  return (
    <div className="flex flex-wrap gap-1.5">
      {selosDaPeca(peca, vencedora).map((selo) => (
        <StatusBadge key={selo.texto} tone={selo.tom}>
          {selo.texto}
        </StatusBadge>
      ))}
    </div>
  );
}

export function ContagemPill({ total, aguardando }: { total: number; aguardando: number }) {
  return (
    <span className="flex shrink-0 items-center gap-1.5 text-xs text-muted-foreground">
      {aguardando > 0 ? (
        <span className="eva-tone-warning rounded-full border px-2 py-0.5 font-medium">
          {aguardando} aguardando
        </span>
      ) : null}
      <span className="rounded-full bg-muted px-2 py-0.5 font-medium text-foreground">{total}</span>
    </span>
  );
}
