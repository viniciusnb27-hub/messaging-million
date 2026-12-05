import { useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Progress } from "@/components/ui/progress";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  BATCH_PRODUCT_LABEL,
  MAX_BATCH,
  estimateMinutes,
  planBatch,
  type BatchForm,
} from "@/lib/eva/chips-lote";
import { createChipsInBatch, type BatchCreateResult } from "@/lib/eva/chips-lote-client";

/**
 * "Adicionar vários": quantidade e prefixo de nome (Chip010 … Chip079). Cria as instâncias uma por
 * vez, com intervalo, e no fim oferece a fila de QR. Só no computador.
 */
export function ChipBatchAddDialog({
  open,
  empresaId,
  existingNames,
  onOpenChange,
  onCreated,
  onStartQueue,
}: {
  open: boolean;
  empresaId: string | null;
  existingNames: readonly string[];
  onOpenChange: (open: boolean) => void;
  /** Chamado quando o lote termina (ou para): atualize a lista de chips. */
  onCreated: () => void;
  onStartQueue: (deviceIds: string[]) => void;
}) {
  const [form, setForm] = useState<BatchForm>({ prefix: "Chip", first: "001", quantity: "10" });
  const [assign, setAssign] = useState(true);
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState<{ done: number; total: number; current: string } | null>(
    null,
  );
  const [result, setResult] = useState<BatchCreateResult | null>(null);
  const stopRef = useRef(false);

  const plan = planBatch(form, existingNames);
  const set = (patch: Partial<BatchForm>) => setForm((current) => ({ ...current, ...patch }));

  const start = async () => {
    if (!plan.ok || !empresaId || running) return;
    stopRef.current = false;
    setResult(null);
    setRunning(true);
    setProgress({ done: 0, total: plan.toCreate.length, current: plan.toCreate[0] ?? "" });
    try {
      const outcome = await createChipsInBatch({
        names: plan.toCreate,
        empresaId,
        assignProduct: assign,
        shouldStop: () => stopRef.current,
        onProgress: (done, total, current) => setProgress({ done, total, current }),
      });
      setResult(outcome);
    } finally {
      setRunning(false);
      onCreated();
    }
  };

  const close = (next: boolean) => {
    if (running) return;
    if (!next) {
      setResult(null);
      setProgress(null);
    }
    onOpenChange(next);
  };

  const percent =
    progress && progress.total > 0 ? Math.round((progress.done / progress.total) * 100) : 0;

  return (
    <Dialog open={open} onOpenChange={close}>
      <DialogContent className="max-w-lg">
        <DialogHeader>
          <DialogTitle>Adicionar vários chips</DialogTitle>
          <DialogDescription>
            Informe o prefixo e a quantidade. A Eva cria os chips um por vez, com intervalo, e
            depois você conecta cada um pelo QR.
          </DialogDescription>
        </DialogHeader>

        {result ? (
          <div className="space-y-3 text-sm" aria-live="polite">
            <p className="font-medium">
              {result.created.length} de{" "}
              {result.created.length + result.failed.length + result.remaining.length} chips
              criados.
            </p>
            {result.paused ? (
              <p className="text-warning">
                O servidor pediu para esperar um pouco antes de criar mais. Faltam{" "}
                {result.remaining.length}. Abra “Adicionar vários” de novo em alguns minutos: os que
                já existem são pulados.
              </p>
            ) : null}
            {result.stopped ? (
              <p className="text-muted-foreground">
                Você parou o lote. Faltam {result.remaining.length}.
              </p>
            ) : null}
            {result.productFailed.length > 0 ? (
              <p className="text-warning">
                {result.productFailed.length} chips foram criados, mas não receberam o produto{" "}
                {BATCH_PRODUCT_LABEL}. Use “Atribuir à {BATCH_PRODUCT_LABEL}” na barra de ações.
              </p>
            ) : null}
            {result.failed.length > 0 ? (
              <ul className="max-h-40 space-y-1 overflow-auto rounded-lg border p-2 text-xs">
                {result.failed.map((item) => (
                  <li key={item.name}>
                    <span className="font-medium">{item.name}</span>: {item.reason}
                  </li>
                ))}
              </ul>
            ) : null}
          </div>
        ) : running && progress ? (
          <div className="space-y-3" aria-live="polite">
            <Progress value={percent} aria-label="Andamento da criação dos chips" />
            <p className="text-sm">
              Criando {Math.min(progress.done + 1, progress.total)} de {progress.total}
              {progress.current ? `: ${progress.current}` : ""}
            </p>
          </div>
        ) : (
          <div className="space-y-4">
            <div className="grid gap-4 sm:grid-cols-3">
              <div className="space-y-2">
                <Label htmlFor="lote-prefixo">Prefixo do nome</Label>
                <Input
                  id="lote-prefixo"
                  value={form.prefix}
                  onChange={(event) => set({ prefix: event.target.value })}
                  maxLength={40}
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="lote-primeiro">Primeiro número</Label>
                <Input
                  id="lote-primeiro"
                  inputMode="numeric"
                  value={form.first}
                  onChange={(event) => set({ first: event.target.value })}
                  maxLength={6}
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="lote-quantidade">Quantidade</Label>
                <Input
                  id="lote-quantidade"
                  inputMode="numeric"
                  value={form.quantity}
                  onChange={(event) => set({ quantity: event.target.value })}
                  maxLength={3}
                />
              </div>
            </div>
            <div className="flex items-center gap-2">
              <Checkbox
                id="lote-produto"
                checked={assign}
                onCheckedChange={(value) => setAssign(value === true)}
              />
              <Label htmlFor="lote-produto">Já atribuir à {BATCH_PRODUCT_LABEL}</Label>
            </div>
            <p className="text-sm text-muted-foreground" aria-live="polite">
              {plan.ok ? (
                <>
                  Serão criados {plan.toCreate.length} chips: {plan.toCreate[0]}
                  {plan.toCreate.length > 1 ? ` … ${plan.toCreate[plan.toCreate.length - 1]}` : ""}.
                  {plan.skipped.length > 0
                    ? ` ${plan.skipped.length} já existem e serão pulados.`
                    : ""}{" "}
                  Leva cerca de {estimateMinutes(plan.toCreate.length)} min. Máximo de {MAX_BATCH}{" "}
                  por vez.
                </>
              ) : (
                <span className="text-warning">{plan.error}</span>
              )}
            </p>
          </div>
        )}

        <DialogFooter className="gap-2">
          {result ? (
            <>
              <Button variant="outline" onClick={() => close(false)}>
                Fechar
              </Button>
              {result.created.length > 0 ? (
                <Button
                  onClick={() => {
                    const ids = result.created.map((item) => item.id);
                    close(false);
                    onStartQueue(ids);
                  }}
                >
                  Conectar agora (fila de QR)
                </Button>
              ) : null}
            </>
          ) : running ? (
            <Button variant="outline" onClick={() => (stopRef.current = true)}>
              Parar depois deste
            </Button>
          ) : (
            <>
              <Button variant="outline" onClick={() => close(false)}>
                Cancelar
              </Button>
              <Button onClick={() => void start()} disabled={!plan.ok || !empresaId}>
                {plan.ok ? `Criar ${plan.toCreate.length} chips` : "Criar chips"}
              </Button>
            </>
          )}
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
