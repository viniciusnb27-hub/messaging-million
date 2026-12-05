import { useCallback, useEffect, useRef, useState } from "react";
import { CheckCircle2, QrCode, RefreshCw, SkipForward, X } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { QR_STATUS_POLL_MS, qrImageSrc, qrRefreshMs } from "@/lib/eva/chip-qr-reconnect";
import { queueView, skipCurrent } from "@/lib/eva/chips-lote";

export type QueueDevice = {
  id: string;
  name: string;
  provider: string | null;
  status: string;
};

type DevicePatch = { status?: string; qr_code?: string | null; phone_number?: string | null };

/**
 * Fila de QR em tela cheia: um QR por vez, grande, para o dono apontar o celular do chip.
 * Quando o chip conecta, a fila avança sozinha. "Pular" deixa o chip para o fim; "Novo QR" repete.
 * A conexão vem de `devices` (mantido pela página); aqui só se pede o QR e se confere o status.
 */
export function ChipQrQueue({
  ids,
  devices,
  onDeviceChange,
  onClose,
}: {
  ids: readonly string[];
  devices: readonly QueueDevice[];
  onDeviceChange: (deviceId: string, patch: DevicePatch) => void;
  onClose: () => void;
}) {
  const [order, setOrder] = useState<string[]>(() => [...ids]);
  const [qr, setQr] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);
  const [requesting, setRequesting] = useState(false);
  const [flash, setFlash] = useState<string | null>(null);

  const byId = new Map(devices.map((device) => [device.id, device]));
  const statusById = Object.fromEntries(
    order.map((id) => [id, byId.get(id)?.status ?? "disconnected"]),
  );
  const view = queueView(order, statusById);
  const current = view.currentId ? (byId.get(view.currentId) ?? null) : null;
  const currentId = view.currentId;

  const requestQr = useCallback(async () => {
    if (!currentId) return;
    setRequesting(true);
    try {
      const { data, error } = await supabase.functions.invoke("device-connect", {
        body: { device_id: currentId },
      });
      if (error) throw error;
      const patch = (data ?? {}) as DevicePatch;
      setFailed(false);
      setQr(patch.qr_code ?? null);
      onDeviceChange(currentId, patch);
    } catch {
      setFailed(true);
    } finally {
      setRequesting(false);
    }
  }, [currentId, onDeviceChange]);

  // Entrou um chip novo na tela: pede o QR dele na hora.
  useEffect(() => {
    setQr(null);
    setFailed(false);
    if (currentId) void requestQr();
    // requestQr muda junto com o id do chip.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [currentId]);

  // Confere a conexão do chip da tela. Quando conecta, `devices` muda e a fila avança sozinha.
  useEffect(() => {
    if (!currentId) return;
    const timer = window.setInterval(async () => {
      try {
        const { data } = await supabase.functions.invoke("device-status", {
          body: { device_id: currentId },
        });
        if ((data as DevicePatch | null)?.status === "connected") {
          onDeviceChange(currentId, data as DevicePatch);
        }
      } catch {
        // Melhor esforço: a próxima volta tenta de novo.
      }
    }, QR_STATUS_POLL_MS);
    return () => window.clearInterval(timer);
  }, [currentId, onDeviceChange]);

  // O QR expira: renova antes.
  useEffect(() => {
    if (!currentId || !qrImageSrc(qr)) return;
    const timer = window.setInterval(() => void requestQr(), qrRefreshMs(current?.provider));
    return () => window.clearInterval(timer);
  }, [currentId, current?.provider, qr, requestQr]);

  // Avisa quando o chip da tela conecta e a fila avança; o aviso some em seguida.
  const previousId = useRef<string | null>(currentId);
  useEffect(() => {
    const previous = previousId.current;
    previousId.current = currentId;
    if (!previous || previous === currentId) return undefined;
    const device = byId.get(previous);
    if (device?.status !== "connected") return undefined;
    setFlash(device.name);
    const timer = window.setTimeout(() => setFlash(null), 1_500);
    return () => window.clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [currentId]);

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);

  const src = qrImageSrc(qr);
  const percent = view.total > 0 ? Math.round((view.connected / view.total) * 100) : 0;

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label="Fila de QR"
      className="fixed inset-0 z-50 flex flex-col items-center gap-4 overflow-auto bg-background p-6"
    >
      <div className="flex w-full max-w-3xl items-center justify-between gap-4">
        <p className="text-2xl font-semibold" aria-live="polite">
          {view.connected} de {view.total} conectados
        </p>
        <Button variant="outline" onClick={onClose} className="min-h-10">
          <X className="mr-2 h-4 w-4" />
          Fechar fila
        </Button>
      </div>
      <Progress value={percent} aria-label="Chips conectados" className="w-full max-w-3xl" />

      {view.done ? (
        <div className="flex flex-1 flex-col items-center justify-center gap-4" aria-live="polite">
          <CheckCircle2 className="h-20 w-20 text-success" />
          <p className="text-3xl font-semibold">Todos os chips conectados</p>
          <Button onClick={onClose} className="min-h-12 px-8">
            Concluir
          </Button>
        </div>
      ) : (
        <div className="flex flex-1 flex-col items-center justify-center gap-4">
          <p className="text-4xl font-semibold">{current?.name ?? "Chip"}</p>
          <p className="text-sm text-muted-foreground">
            No celular do chip: WhatsApp, Aparelhos conectados, Conectar um aparelho, e escaneie.
          </p>
          <div className="flex h-[min(60vh,26rem)] w-[min(60vh,26rem)] items-center justify-center rounded-lg border bg-[var(--eva-qr-surface)] p-3">
            {src ? (
              <img
                src={src}
                alt={`QR Code para conectar ${current?.name ?? "o chip"}`}
                className="h-full w-full object-contain"
              />
            ) : failed ? (
              <div className="flex flex-col items-center gap-2 text-center text-sm text-destructive">
                <QrCode className="h-10 w-10 text-muted-foreground" />
                Não foi possível gerar o QR agora. Toque em “Novo QR” ou pule este chip.
              </div>
            ) : (
              <div className="flex flex-col items-center gap-2 text-sm text-muted-foreground">
                <RefreshCw className="h-8 w-8 animate-spin" />
                Gerando QR…
              </div>
            )}
          </div>
          <p className="min-h-6 text-sm text-success" aria-live="polite">
            {flash ? `${flash} conectado.` : ""}
          </p>
          <div className="flex flex-wrap justify-center gap-3">
            <Button
              variant="outline"
              className="min-h-12"
              disabled={view.pending < 2}
              onClick={() => setOrder((current) => skipCurrent(current, statusById))}
            >
              <SkipForward className="mr-2 h-4 w-4" />
              Pular
            </Button>
            <Button className="min-h-12" disabled={requesting} onClick={() => void requestQr()}>
              <RefreshCw className="mr-2 h-4 w-4" />
              {requesting ? "Gerando…" : "Novo QR"}
            </Button>
          </div>
          <p className="text-xs text-muted-foreground">
            O código se renova sozinho. A fila avança quando o chip conecta.
          </p>
        </div>
      )}
    </div>
  );
}
