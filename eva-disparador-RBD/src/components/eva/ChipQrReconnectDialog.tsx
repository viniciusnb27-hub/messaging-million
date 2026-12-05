import { useCallback, useEffect, useRef, useState } from "react";
import { CheckCircle2, QrCode, RefreshCw } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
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
  QR_STATUS_POLL_MS,
  qrImageSrc,
  qrRefreshMs,
  reconnectStage,
} from "@/lib/eva/chip-qr-reconnect";

export type QrReconnectDevice = {
  id: string;
  name: string;
  provider: string | null;
  status: string;
  qr_code?: string | null;
  phone_number?: string | null;
};

type DevicePatch = Partial<Pick<QrReconnectDevice, "status" | "qr_code" | "phone_number">>;

/**
 * Um clique: abre, pede o QR, renova antes de expirar, confere a conexão a cada 4 s e
 * fecha sozinho quando o WhatsApp conecta. Não envia mensagem.
 */
export function ChipQrReconnectDialog({
  device,
  onOpenChange,
  onDeviceChange,
}: {
  device: QrReconnectDevice | null;
  onOpenChange: (open: boolean) => void;
  onDeviceChange: (deviceId: string, patch: DevicePatch) => void;
}) {
  const [status, setStatus] = useState<string | null>(null);
  const [qr, setQr] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);
  const [requesting, setRequesting] = useState(false);
  const deviceId = device?.id ?? null;
  const notifiedRef = useRef(false);

  const apply = useCallback(
    (patch: DevicePatch) => {
      if (!deviceId) return;
      if (patch.status) setStatus(patch.status);
      if (patch.qr_code !== undefined) setQr(patch.qr_code ?? null);
      onDeviceChange(deviceId, patch);
    },
    [deviceId, onDeviceChange],
  );

  const requestQr = useCallback(async () => {
    if (!deviceId) return;
    setRequesting(true);
    try {
      const { data, error } = await supabase.functions.invoke("device-connect", {
        body: { device_id: deviceId },
      });
      if (error) throw error;
      setFailed(false);
      apply((data ?? {}) as DevicePatch);
    } catch {
      setFailed(true);
    } finally {
      setRequesting(false);
    }
  }, [apply, deviceId]);

  // Abriu: pede o QR na hora.
  useEffect(() => {
    if (!device) return;
    notifiedRef.current = false;
    setStatus(device.status === "connected" ? "connecting" : device.status);
    setQr(null);
    setFailed(false);
    void requestQr();
    // Só quando troca de chip; requestQr muda junto com o id.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [deviceId]);

  const stage = reconnectStage({ status, qr, failed });

  // Confere a conexão enquanto o QR está na tela.
  useEffect(() => {
    if (!deviceId || stage === "connected") return;
    const timer = window.setInterval(async () => {
      try {
        const { data } = await supabase.functions.invoke("device-status", {
          body: { device_id: deviceId },
        });
        if (data?.status === "connected") apply(data as DevicePatch);
      } catch {
        // Melhor esforço: a próxima volta tenta de novo.
      }
    }, QR_STATUS_POLL_MS);
    return () => window.clearInterval(timer);
  }, [apply, deviceId, stage]);

  // Renova o QR antes de expirar.
  useEffect(() => {
    if (!deviceId || stage !== "scan") return;
    const timer = window.setInterval(() => void requestQr(), qrRefreshMs(device?.provider));
    return () => window.clearInterval(timer);
  }, [device?.provider, deviceId, requestQr, stage]);

  // Conectou: avisa e fecha.
  useEffect(() => {
    if (stage !== "connected" || notifiedRef.current) return;
    notifiedRef.current = true;
    toast.success(`${device?.name ?? "Chip"} conectado.`);
    const timer = window.setTimeout(() => onOpenChange(false), 1_200);
    return () => window.clearTimeout(timer);
  }, [device?.name, onOpenChange, stage]);

  const src = qrImageSrc(qr);

  return (
    <Dialog open={Boolean(device)} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-sm">
        <DialogHeader>
          <DialogTitle>Reconectar {device?.name ?? "chip"}</DialogTitle>
          <DialogDescription>
            No celular do chip: WhatsApp → Aparelhos conectados → Conectar um aparelho → escaneie.
          </DialogDescription>
        </DialogHeader>
        <div
          className="flex min-h-72 flex-col items-center justify-center gap-3 rounded-lg border bg-card p-4"
          aria-live="polite"
        >
          {stage === "connected" ? (
            <>
              <CheckCircle2 className="h-12 w-12 text-success" />
              <p className="text-sm font-medium text-success">Conectado</p>
            </>
          ) : stage === "scan" && src ? (
            <>
              <img
                src={src}
                alt={`QR Code para conectar ${device?.name ?? "o chip"}`}
                className="h-64 w-64 object-contain"
              />
              <p className="text-xs text-muted-foreground">
                O código se renova sozinho. Esta janela fecha quando conectar.
              </p>
            </>
          ) : stage === "error" ? (
            <>
              <QrCode className="h-10 w-10 text-muted-foreground" />
              <p className="text-center text-sm text-destructive">
                Não foi possível gerar o QR agora. Confira se a instância existe no provedor e tente
                de novo.
              </p>
            </>
          ) : (
            <>
              <RefreshCw className="h-8 w-8 animate-spin text-muted-foreground" />
              <p className="text-sm text-muted-foreground">Gerando QR…</p>
            </>
          )}
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            Fechar
          </Button>
          {stage !== "connected" ? (
            <Button onClick={() => void requestQr()} disabled={requesting}>
              <RefreshCw className="mr-1 h-4 w-4" />
              {requesting ? "Gerando…" : "Novo QR"}
            </Button>
          ) : null}
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
