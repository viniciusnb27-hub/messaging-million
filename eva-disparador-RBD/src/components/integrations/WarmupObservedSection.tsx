import { useCallback, useEffect, useState } from "react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { toast } from "sonner";
import {
  loadWarmupObserved,
  loadWarmupThread,
  resolveWarmupReview,
  type WarmupObserved,
  type WarmupObservedChip,
  type WarmupObservedReview,
  type WarmupThreadMessage,
} from "@/lib/eva/warmup-client";
import { describeError } from "@/lib/eva/conversation-errors";

const STATE_LABEL: Record<WarmupObservedChip["state"], string> = {
  aquecendo: "Aquecendo",
  em_disparo: "Em disparo",
  pausado: "Pausado",
};
const STATE_TONE = { aquecendo: "info", em_disparo: "success", pausado: "warning" } as const;
const ALERT_LABEL: Record<WarmupObservedChip["alerts"][number]["kind"], string> = {
  cliente_em_aquecimento: "Cliente no aquecimento",
  revisar: "Revisar",
  revisar_atrasado: "Revisão atrasada",
  bloqueio: "Bloqueio",
  sem_trafego: "Sem tráfego",
};

const SUGGESTION_LABEL = {
  robot: "parece aquecimento",
  human: "parece cliente",
  unsure: "sem certeza",
} as const;

const formatWhen = (value: string | null | undefined) => {
  if (!value) return "Nenhum ainda";
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Nenhum ainda"
    : date.toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" });
};

function ReviewRow({
  empresaId,
  review,
  canManage,
  onDone,
}: {
  empresaId: string;
  review: WarmupObservedReview;
  canManage: boolean;
  onDone: () => void;
}) {
  const [choice, setChoice] = useState<"customer" | "warmup" | null>(null);
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);

  const confirm = async () => {
    if (!choice) return;
    if (reason.trim().length < 5) return toast.error("Escreva o motivo (pelo menos 5 letras).");
    setBusy(true);
    try {
      const result = await resolveWarmupReview(empresaId, review.id, choice, reason.trim());
      if (!result) return toast.error("Aquecimento observado ainda não está disponível.");
      toast.success("Revisão registrada.");
      setChoice(null);
      setReason("");
      onDone();
    } catch (error) {
      toast.error(describeError(error, "Não foi possível registrar a revisão."));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-2 border-t border-border/55 py-3 first:border-t-0 first:pt-0">
      <p className="text-sm font-medium text-foreground">
        {review.partnerPhone}{" "}
        <span className="text-muted-foreground">· {formatWhen(review.observedAt)}</span>
      </p>
      <p className="text-sm text-muted-foreground">{review.text ?? "(texto só para o dono)"}</p>
      <p className="text-xs text-muted-foreground">
        A conversa e o lead já estão no funil; só a resposta da IA espera. Prazo:{" "}
        {formatWhen(review.dueAt)} (depois disso a IA responde como cliente).
        {review.suggestion ? ` Sugestão: ${SUGGESTION_LABEL[review.suggestion]}.` : ""}
      </p>
      {canManage ? (
        choice ? (
          <div className="grid gap-3 sm:grid-cols-[minmax(0,1fr)_auto_auto] sm:items-end">
            <div className="space-y-2">
              <Label htmlFor={`warmup-review-${review.id}`}>
                Motivo ({choice === "customer" ? "é cliente" : "é aquecimento"})
              </Label>
              <Input
                id={`warmup-review-${review.id}`}
                value={reason}
                maxLength={300}
                onChange={(event) => setReason(event.target.value)}
              />
            </div>
            <Button className="min-h-11" onClick={() => void confirm()} disabled={busy}>
              Confirmar
            </Button>
            <Button className="min-h-11" variant="outline" onClick={() => setChoice(null)}>
              Cancelar
            </Button>
          </div>
        ) : (
          <div className="flex flex-wrap gap-2">
            <Button className="min-h-11" variant="outline" onClick={() => setChoice("customer")}>
              É cliente
            </Button>
            <Button className="min-h-11" variant="outline" onClick={() => setChoice("warmup")}>
              É aquecimento
            </Button>
          </div>
        )
      ) : null}
    </div>
  );
}

function ChipCard({ empresaId, chip }: { empresaId: string; chip: WarmupObservedChip }) {
  const [open, setOpen] = useState<string | null>(null);
  const [thread, setThread] = useState<WarmupThreadMessage[] | null>(null);
  const [loading, setLoading] = useState(false);

  const openThread = async (phone: string) => {
    if (open === phone) return setOpen(null);
    setOpen(phone);
    setThread(null);
    setLoading(true);
    try {
      const result = await loadWarmupThread(empresaId, chip.deviceId, phone);
      setThread(result?.messages ?? []);
    } catch (error) {
      toast.error(describeError(error, "Não foi possível abrir a conversa."));
      setOpen(null);
    } finally {
      setLoading(false);
    }
  };

  return (
    <GlassCard className="space-y-3 p-4" data-testid="warmup-observed-chip">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="text-sm font-semibold text-foreground">
          {chip.name}{" "}
          <span className="font-normal text-muted-foreground">••••{chip.phoneSuffix}</span>
        </p>
        <StatusBadge tone={STATE_TONE[chip.state]}>{STATE_LABEL[chip.state]}</StatusBadge>
      </div>
      <p className="text-sm text-muted-foreground">
        Último disparo: {formatWhen(chip.lastDispatchAt)}
      </p>
      {chip.alerts.length ? (
        <div className="flex flex-wrap gap-2">
          {chip.alerts.map((alert, index) => (
            <StatusBadge key={`${alert.kind}-${index}`} tone="warning">
              {ALERT_LABEL[alert.kind]}: {alert.detail}
            </StatusBadge>
          ))}
        </div>
      ) : null}
      <table className="w-full text-sm">
        <thead>
          <tr className="text-left text-muted-foreground">
            <th className="py-1 font-medium">Dia</th>
            <th className="py-1 font-medium">Entrada</th>
            <th className="py-1 font-medium">Saída</th>
          </tr>
        </thead>
        <tbody>
          {chip.perDay.map((row) => (
            <tr key={row.day} className="border-t border-border/55">
              <td className="py-1">{row.day}</td>
              <td className="py-1">{row.inbound}</td>
              <td className="py-1">{row.outbound}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <div>
        <p className="mb-1 text-sm font-medium text-foreground">Conversas recentes</p>
        {chip.conversations.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhuma conversa observada.</p>
        ) : (
          chip.conversations.map((conv) => (
            <div
              key={conv.partnerPhone}
              className="border-t border-border/55 py-2 first:border-t-0"
            >
              <button
                type="button"
                className="min-h-11 w-full text-left"
                aria-expanded={open === conv.partnerPhone}
                onClick={() => void openThread(conv.partnerPhone)}
              >
                <span className="text-sm font-medium text-foreground">{conv.partnerPhone}</span>
                <span className="text-sm text-muted-foreground">
                  {" "}
                  · {conv.messages} msg · {formatWhen(conv.lastAt)}
                </span>
                <span className="block truncate text-sm text-muted-foreground">
                  {conv.lastText ?? "(sem texto)"}
                </span>
              </button>
              {open === conv.partnerPhone ? (
                <div className="mt-2 max-h-72 space-y-1 overflow-y-auto rounded-xl bg-muted/40 p-3">
                  {loading ? (
                    <p className="text-sm text-muted-foreground">Carregando conversa...</p>
                  ) : thread && thread.length ? (
                    thread.map((msg) => (
                      <p key={msg.id} className="text-sm">
                        <span className="text-muted-foreground">
                          {msg.direction === "in" ? "Recebida" : "Enviada"} ·{" "}
                          {formatWhen(msg.observedAt)}:
                        </span>{" "}
                        {msg.text ?? "(sem texto)"}
                      </p>
                    ))
                  ) : (
                    <p className="text-sm text-muted-foreground">Sem mensagens.</p>
                  )}
                </div>
              ) : null}
            </div>
          ))
        )}
      </div>
    </GlassCard>
  );
}

export function WarmupObservedSection({ empresaId }: { empresaId: string }) {
  const [data, setData] = useState<WarmupObserved | null | undefined>(undefined);
  const [failed, setFailed] = useState(false);

  const load = useCallback(async () => {
    try {
      setFailed(false);
      setData(await loadWarmupObserved(empresaId));
    } catch (error) {
      setFailed(true);
      toast.error(describeError(error, "Não foi possível ler o aquecimento observado."));
    }
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  if (failed)
    return (
      <p className="text-sm text-muted-foreground">
        Não foi possível ler o aquecimento observado agora.
      </p>
    );
  if (data === undefined)
    return <p className="text-sm text-muted-foreground">Carregando aquecimento observado...</p>;
  if (data === null)
    return (
      <p className="text-sm text-muted-foreground">
        Aquecimento observado ainda não está disponível.
      </p>
    );
  if (!data.enabled)
    return (
      <p className="text-sm text-muted-foreground">
        Monitoramento do aquecimento desligado (flag eva.aquecimento_observado).
      </p>
    );

  return (
    <section className="space-y-4" data-testid="warmup-observed">
      <h3 className="text-base font-semibold text-foreground">Aquecimento por chip</h3>
      {data.reviews.length ? (
        <GlassCard className="p-4">
          <p className="mb-2 text-sm font-semibold text-foreground">Para revisar</p>
          {data.reviews.map((review) => (
            <ReviewRow
              key={review.id}
              empresaId={empresaId}
              review={review}
              canManage={data.ownerCanManage}
              onDone={() => void load()}
            />
          ))}
        </GlassCard>
      ) : null}
      {data.chips.length === 0 ? (
        <p className="text-sm text-muted-foreground">Nenhum chip para observar.</p>
      ) : (
        data.chips.map((chip) => <ChipCard key={chip.deviceId} empresaId={empresaId} chip={chip} />)
      )}
    </section>
  );
}
