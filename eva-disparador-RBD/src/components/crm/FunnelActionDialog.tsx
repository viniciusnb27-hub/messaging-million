import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { RadioGroup, RadioGroupItem } from "@/components/ui/radio-group";
import { Textarea } from "@/components/ui/textarea";
import { moneyBRL } from "@/lib/eva/crm-receita";
import {
  FUNNEL_ACTION_COPY,
  fetchDiretoriaCancelQuote,
  type DiretoriaCancelQuote,
  type DiretoriaFineDecision,
  type FunnelAction,
} from "@/lib/eva/funil-mobimedical";

export type FunnelActionRequest = {
  leadId: string;
  leadName: string;
  action: FunnelAction;
};

type QuoteState =
  | { status: "idle" }
  | { status: "loading" }
  | { status: "ready"; quote: DiretoriaCancelQuote }
  | { status: "error" };

const FINE_DESTINATION_COPY: Record<DiretoriaCancelQuote["fineDestination"], string> = {
  SEM_MULTA: "",
  ASAAS: "Se cobrar, a multa vai para cobrança por PIX.",
  CONFERENCIA:
    "Se cobrar, a multa fica pendente para o financeiro conferir antes de qualquer cobrança.",
};

/**
 * Pede o motivo (e a confirmação, no cancelamento) antes de chamar a ação da etapa. No
 * cancelamento pela Diretoria mostra antes a prévia (multa e fim do acesso) e, se houver multa,
 * pede a decisão: cobrar ou dispensar com motivo.
 */
export function FunnelActionDialog({
  request,
  busy,
  empresaId,
  onCancel,
  onConfirm,
}: {
  request: FunnelActionRequest | null;
  busy: boolean;
  empresaId?: string;
  onCancel: () => void;
  onConfirm: (reason: string, confirmed: boolean, fine?: DiretoriaFineDecision) => void;
}) {
  const [reason, setReason] = useState("");
  const [confirmed, setConfirmed] = useState(false);
  const [fineChoice, setFineChoice] = useState<"" | "cobrar" | "dispensar">("");
  const [waiveReason, setWaiveReason] = useState("");
  const [quoteState, setQuoteState] = useState<QuoteState>({ status: "idle" });

  useEffect(() => {
    setReason("");
    setConfirmed(false);
    setFineChoice("");
    setWaiveReason("");
    if (!request || request.action !== "CANCELADO" || !empresaId) {
      setQuoteState({ status: "idle" });
      return;
    }
    let active = true;
    setQuoteState({ status: "loading" });
    void fetchDiretoriaCancelQuote(empresaId, request.leadId).then(({ quote }) => {
      if (!active) return;
      setQuoteState(quote ? { status: "ready", quote } : { status: "error" });
    });
    return () => {
      active = false;
    };
  }, [request, empresaId]);

  const copy = request ? FUNNEL_ACTION_COPY[request.action] : null;
  const reasonOk = reason.trim().length >= 3 && reason.trim().length <= 500;
  const quote = quoteState.status === "ready" ? quoteState.quote : null;
  const hasFine = Boolean(quote && quote.fineCents > 0);
  const waiveOk = waiveReason.trim().length >= 3 && waiveReason.trim().length <= 500;
  const fineOk = !hasFine || fineChoice === "cobrar" || (fineChoice === "dispensar" && waiveOk);
  const canSubmit =
    Boolean(copy) &&
    reasonOk &&
    (!copy?.requiresConfirmation || confirmed) &&
    quoteState.status !== "loading" &&
    fineOk &&
    !busy;

  const submit = () => {
    if (!canSubmit) return;
    if (hasFine) {
      onConfirm(reason, confirmed, { charge: fineChoice === "cobrar", waiveReason });
    } else {
      onConfirm(reason, confirmed);
    }
  };

  return (
    <Dialog open={Boolean(request)} onOpenChange={(open) => !open && !busy && onCancel()}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-md">
        {copy && request ? (
          <form
            onSubmit={(event) => {
              event.preventDefault();
              submit();
            }}
            className="space-y-4"
          >
            <DialogHeader>
              <DialogTitle>{copy.title}</DialogTitle>
              <DialogDescription>
                {request.leadName}: {copy.description}
              </DialogDescription>
            </DialogHeader>

            {request.action === "CANCELADO" && quoteState.status !== "idle" && (
              <div
                className="space-y-2 rounded-lg border border-border/60 bg-muted/40 p-3 text-sm"
                data-testid="funil-previa-cancelamento"
              >
                {quoteState.status === "loading" && (
                  <p className="text-muted-foreground">Calculando a prévia…</p>
                )}
                {quoteState.status === "error" && (
                  <p className="text-muted-foreground">
                    Não foi possível carregar a prévia agora. Se houver multa, o cancelamento pede a
                    sua decisão antes de continuar.
                  </p>
                )}
                {quote && (
                  <>
                    <div className="flex items-center justify-between gap-3">
                      <span className="text-muted-foreground">Acesso</span>
                      <span className="font-medium">Termina ao confirmar</span>
                    </div>
                    <div className="flex items-center justify-between gap-3">
                      <span className="text-muted-foreground">Multa da fidelidade</span>
                      <span className="font-medium">
                        {hasFine ? moneyBRL.format(quote.fineCents / 100) : "Sem multa"}
                      </span>
                    </div>
                    {hasFine && quote.remainingMonths != null && (
                      <p className="text-xs text-muted-foreground">
                        30% dos {quote.remainingMonths}{" "}
                        {quote.remainingMonths === 1 ? "mês que falta" : "meses que faltam"} da
                        fidelidade.
                      </p>
                    )}
                    {hasFine && (
                      <p className="text-xs text-muted-foreground">
                        {FINE_DESTINATION_COPY[quote.fineDestination]}
                      </p>
                    )}
                  </>
                )}
              </div>
            )}

            {hasFine && (
              <div className="space-y-2">
                <Label>O que fazer com a multa?</Label>
                <RadioGroup
                  value={fineChoice}
                  onValueChange={(value) => setFineChoice(value as "cobrar" | "dispensar")}
                  className="gap-2"
                >
                  <div className="flex items-center gap-2">
                    <RadioGroupItem value="cobrar" id="funil-multa-cobrar" />
                    <Label htmlFor="funil-multa-cobrar" className="font-normal">
                      Cobrar a multa
                    </Label>
                  </div>
                  <div className="flex items-center gap-2">
                    <RadioGroupItem value="dispensar" id="funil-multa-dispensar" />
                    <Label htmlFor="funil-multa-dispensar" className="font-normal">
                      Dispensar a multa
                    </Label>
                  </div>
                </RadioGroup>
                {fineChoice === "dispensar" && (
                  <div className="space-y-2">
                    <Label htmlFor="funil-motivo-dispensa">Motivo da dispensa</Label>
                    <Textarea
                      id="funil-motivo-dispensa"
                      value={waiveReason}
                      maxLength={500}
                      onChange={(event) => setWaiveReason(event.target.value)}
                      placeholder="Por que a multa não será cobrada"
                    />
                  </div>
                )}
              </div>
            )}

            <div className="space-y-2">
              <Label htmlFor="funil-motivo">Motivo</Label>
              <Textarea
                id="funil-motivo"
                value={reason}
                maxLength={500}
                onChange={(event) => setReason(event.target.value)}
                placeholder="Escreva em poucas palavras por quê"
              />
            </div>
            {copy.requiresConfirmation && (
              <div className="flex items-start gap-2">
                <Checkbox
                  id="funil-confirmar"
                  checked={confirmed}
                  onCheckedChange={(value) => setConfirmed(value === true)}
                />
                <Label htmlFor="funil-confirmar" className="text-sm font-normal leading-snug">
                  Confirmo o cancelamento deste cliente.
                </Label>
              </div>
            )}
            <DialogFooter className="gap-2">
              <Button type="button" variant="outline" onClick={onCancel} disabled={busy}>
                Voltar
              </Button>
              <Button
                type="submit"
                variant={request.action === "CANCELADO" ? "destructive" : "default"}
                disabled={!canSubmit}
              >
                {busy ? "Aplicando…" : copy.confirm}
              </Button>
            </DialogFooter>
          </form>
        ) : null}
      </DialogContent>
    </Dialog>
  );
}
