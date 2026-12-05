import { useState } from "react";
import { Flame, Layers, QrCode, Rocket } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { GlassCard } from "@/components/eva/primitives";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  BULK_COPY,
  bulkEligibility,
  bulkSummary,
  type BulkAction,
  type BulkResult,
} from "@/lib/eva/chips-lote";
import { assignProductToChips, releaseChipsForSales, warmChips } from "@/lib/eva/chips-lote-client";
import type { ChipView } from "@/lib/eva/chips-unified";
import type { ChipPoolOverview } from "@/lib/eva/chip-pool-client";
import type { WarmupOverview } from "@/lib/eva/warmup-client";

const ICONS: Record<BulkAction, typeof Layers> = {
  product: Layers,
  warm: Flame,
  release: Rocket,
  connect: QrCode,
};

const ORDER: BulkAction[] = ["connect", "product", "warm", "release"];

/**
 * Ações em massa da tela Chips: cada botão mostra quantos chips são elegíveis, pede confirmação
 * e só age sobre esses. Só no computador: no celular a tela é para acompanhar.
 */
export function ChipBatchBar({
  empresaId,
  canManage,
  views,
  warmup,
  pool,
  deviceProducts,
  onQueue,
  onChanged,
}: {
  empresaId: string;
  /** Dono com permissão de gerir chips: sem ela, a atribuição de produto não aparece. */
  canManage: boolean;
  views: readonly ChipView[];
  warmup: WarmupOverview | null;
  pool: ChipPoolOverview | null;
  deviceProducts: Readonly<Record<string, string | null>>;
  onQueue: (deviceIds: string[]) => void;
  /** Depois de uma ação: recarregue produtos e estados. */
  onChanged: () => void;
}) {
  const [asking, setAsking] = useState<BulkAction | null>(null);
  // Os chips escolhidos ao abrir a confirmação: a lista não muda enquanto a ação roda.
  const [targetIds, setTargetIds] = useState<string[]>([]);
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null);
  const [result, setResult] = useState<{ text: string; value: BulkResult } | null>(null);

  const eligible = bulkEligibility({ views, warmup, deviceProducts });
  const byId = new Map(views.map((view) => [view.deviceId, view]));
  const names = (ids: string[]) => ids.map((id) => byId.get(id)?.name ?? "Chip");

  const close = () => {
    if (running) return;
    setAsking(null);
    setResult(null);
    setProgress(null);
    setTargetIds([]);
  };

  const ask = (action: BulkAction) => {
    setTargetIds(eligible[action]);
    setAsking(action);
  };

  const run = async (action: BulkAction) => {
    const ids = targetIds;
    if (ids.length === 0) return;
    if (action === "connect") {
      setAsking(null);
      onQueue(ids);
      return;
    }
    const chosen = ids.map((id) => byId.get(id)).filter((view): view is ChipView => Boolean(view));
    setRunning(true);
    setProgress({ done: 0, total: chosen.length });
    const onProgress = (done: number, total: number) => setProgress({ done, total });
    try {
      let value: BulkResult;
      if (action === "product") {
        value = await assignProductToChips({
          empresaId,
          targets: chosen.map((view) => ({ deviceId: view.deviceId, name: view.name })),
          onProgress,
        });
      } else if (action === "warm") {
        value = await warmChips({ empresaId, views: chosen, warmup, onProgress });
      } else {
        value = await releaseChipsForSales({ empresaId, views: chosen, warmup, pool, onProgress });
      }
      setResult({ text: bulkSummary(BULK_COPY[action].done, value), value });
    } catch {
      setResult({
        text: "Não foi possível concluir. Nada foi perdido: confira os chips e tente de novo.",
        value: { ok: [], failed: [] },
      });
    } finally {
      setRunning(false);
      onChanged();
    }
  };

  const visible = ORDER.filter(
    (action) => eligible[action].length > 0 && (action !== "product" || canManage),
  );
  if (visible.length === 0 && asking === null) return null;
  const copy = asking ? BULK_COPY[asking] : null;
  const count = targetIds.length;

  return (
    <>
      <GlassCard className="hidden flex-wrap items-center gap-3 p-4 md:flex">
        <p className="mr-2 text-sm font-medium">Ações em lote</p>
        {visible.map((action) => {
          const Icon = ICONS[action];
          return (
            <Button
              key={action}
              variant={action === "connect" ? "default" : "outline"}
              className="min-h-10"
              onClick={() => ask(action)}
            >
              <Icon className="mr-2 h-4 w-4" />
              {BULK_COPY[action].button} ({eligible[action].length})
            </Button>
          );
        })}
      </GlassCard>
      <p className="text-xs text-muted-foreground md:hidden">
        Para conectar, aquecer ou liberar vários chips de uma vez, abra a Eva no computador.
      </p>

      <Dialog open={asking !== null} onOpenChange={(open) => !open && close()}>
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>
              {copy?.title} ({count})
            </DialogTitle>
            <DialogDescription>{copy?.body}</DialogDescription>
          </DialogHeader>
          {result ? (
            <div className="space-y-2 text-sm" aria-live="polite">
              <p className="font-medium">{result.text}</p>
              {result.value.failed.length > 0 ? (
                <ul className="max-h-48 space-y-1 overflow-auto rounded-lg border p-2 text-xs">
                  {result.value.failed.map((item) => (
                    <li key={item.deviceId}>
                      <span className="font-medium">{item.name}</span>: {item.reason}
                    </li>
                  ))}
                </ul>
              ) : null}
            </div>
          ) : running && progress ? (
            <div className="space-y-2" aria-live="polite">
              <Progress
                value={progress.total ? Math.round((progress.done / progress.total) * 100) : 0}
                aria-label="Andamento da ação em lote"
              />
              <p className="text-sm">
                {progress.done} de {progress.total}
              </p>
            </div>
          ) : asking ? (
            <p className="max-h-32 overflow-auto text-xs text-muted-foreground">
              {names(targetIds).join(", ")}
            </p>
          ) : null}
          <DialogFooter className="gap-2">
            {result ? (
              <Button onClick={close}>Fechar</Button>
            ) : (
              <>
                <Button variant="outline" onClick={close} disabled={running}>
                  Cancelar
                </Button>
                <Button onClick={() => asking && void run(asking)} disabled={running || !asking}>
                  {running ? "Em andamento…" : `${copy?.confirm} (${count})`}
                </Button>
              </>
            )}
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
