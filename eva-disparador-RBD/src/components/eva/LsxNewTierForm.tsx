import { useRef, useState, type FormEvent } from "react";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useRegisterFranchiseLsxReference } from "@/lib/eva/revenda-client";
import { parseMoneyToCents } from "@/lib/eva/revenda-share-view";
import { describeError } from "@/lib/eva/conversation-errors";

/**
 * Nova faixa da referência LSX por vida. A faixa antiga não é alterada: a nova passa a valer na
 * data de início (o histórico fica como prova). Mora só em Integrações → LSX.
 */
export function LsxNewTierForm({
  empresaId,
  embedded = false,
}: {
  empresaId?: string | null;
  /** Dentro de outro cartão (Integrações → LSX): sem moldura própria. */
  embedded?: boolean;
}) {
  const register = useRegisterFranchiseLsxReference();
  const key = useRef<string | null>(null);
  const [minLives, setMinLives] = useState("");
  const [maxLives, setMaxLives] = useState("");
  const [price, setPrice] = useState("");
  const [from, setFrom] = useState("");
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [done, setDone] = useState(false);

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!empresaId) return;
    setError(null);
    setDone(false);
    const min = Number(minLives);
    const max = maxLives.trim() === "" ? null : Number(maxLives);
    const cents = parseMoneyToCents(price);
    if (!Number.isInteger(min) || min < 0) return setError("Informe a partir de quantas vidas.");
    if (max !== null && (!Number.isInteger(max) || max < min))
      return setError("O máximo de vidas não pode ser menor que o mínimo.");
    if (cents === null || cents <= 0) return setError("Informe o custo por vida, como 6,90.");
    if (!from) return setError("Informe a data de início.");
    if (reason.trim().length < 3) return setError("Conte o motivo da nova faixa.");
    key.current ??= crypto.randomUUID();
    try {
      await register.mutateAsync({
        empresaId,
        version: `lsx-${from.replaceAll("-", "")}-${min}`,
        tierCode: max === null ? `DE_${min}_EM_DIANTE` : `DE_${min}_A_${max}`,
        minLives: min,
        maxLives: max,
        costPerLifeCents: cents,
        effectiveFrom: from,
        reason: reason.trim(),
        idempotencyKey: key.current,
      });
      key.current = null;
      setDone(true);
      setMinLives("");
      setMaxLives("");
      setPrice("");
      setFrom("");
      setReason("");
    } catch (cause) {
      setError(describeError(cause, "Não foi possível registrar a faixa."));
    }
  }

  return (
    <Frame embedded={embedded}>
      <form className="space-y-4" onSubmit={(event) => void submit(event)}>
        <h2 className="font-semibold">Nova faixa</h2>
        <div className="grid gap-3 sm:grid-cols-2">
          <div className="space-y-1.5">
            <Label htmlFor="lsx-min">A partir de (vidas)</Label>
            <Input
              id="lsx-min"
              inputMode="numeric"
              value={minLives}
              onChange={(event) => setMinLives(event.target.value)}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="lsx-max">Até (vidas, opcional)</Label>
            <Input
              id="lsx-max"
              inputMode="numeric"
              value={maxLives}
              onChange={(event) => setMaxLives(event.target.value)}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="lsx-price">Custo por vida (R$)</Label>
            <Input
              id="lsx-price"
              inputMode="decimal"
              placeholder="6,90"
              value={price}
              onChange={(event) => setPrice(event.target.value)}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="lsx-from">Vale a partir de</Label>
            <Input
              id="lsx-from"
              type="date"
              value={from}
              onChange={(event) => setFrom(event.target.value)}
            />
          </div>
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="lsx-reason">Motivo</Label>
          <Input
            id="lsx-reason"
            value={reason}
            onChange={(event) => setReason(event.target.value)}
          />
        </div>
        {error ? (
          <p role="alert" className="text-xs text-destructive">
            {error}
          </p>
        ) : null}
        {done ? (
          <p role="status" className="text-xs text-muted-foreground">
            Faixa registrada.
          </p>
        ) : null}
        <Button type="submit" disabled={register.isPending || !empresaId}>
          Registrar faixa
        </Button>
      </form>
    </Frame>
  );
}

function Frame({ embedded, children }: { embedded: boolean; children: React.ReactNode }) {
  return embedded ? (
    <div className="border-t border-border/55 pt-4">{children}</div>
  ) : (
    <GlassCard className="p-5 sm:p-6">{children}</GlassCard>
  );
}
