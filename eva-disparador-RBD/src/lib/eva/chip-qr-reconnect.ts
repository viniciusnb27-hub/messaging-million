/**
 * Reconexão de chip por QR a partir da tela de dispositivos. O navegador só chama as
 * funções que já existem (device-connect gera o QR, device-status confere a conexão);
 * aqui ficam as regras puras da tela, testadas sem rede.
 */

export type QrReconnectStage = "requesting" | "scan" | "connected" | "error";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** O QR vem como data URI (uazapi) ou base64 puro (Evolution). */
export function qrImageSrc(qr: string | null | undefined): string | null {
  const value = qr?.trim();
  if (!value) return null;
  if (value.startsWith("data:image/")) return value;
  if (/^[A-Za-z0-9+/=\s]+$/.test(value)) return `data:image/png;base64,${value.replace(/\s/g, "")}`;
  return null;
}

/** O QR expira: renova um pouco antes (uazapi ~45 s, Evolution ~40 s). */
export function qrRefreshMs(provider: string | null | undefined): number {
  return provider === "uazapi" ? 40_000 : 30_000;
}

export const QR_STATUS_POLL_MS = 4_000;

export function reconnectStage(input: {
  status: string | null | undefined;
  qr: string | null | undefined;
  failed: boolean;
}): QrReconnectStage {
  if (input.status === "connected") return "connected";
  if (input.failed) return "error";
  return qrImageSrc(input.qr) ? "scan" : "requesting";
}

/** `/devices?reconectar=<id>` abre direto o QR daquele chip (link vindo da campanha). */
export function reconnectDeviceFromSearch(search: string | URLSearchParams): string | null {
  const params = typeof search === "string" ? new URLSearchParams(search) : search;
  const value = params.get("reconectar")?.trim() ?? "";
  return UUID_RE.test(value) ? value : null;
}

export function needsReconnect(status: string | null | undefined): boolean {
  return status !== "connected";
}
