/**
 * Conta única de chips (dispositivos de WhatsApp) da Diretoria.
 *
 * Cockpit, Visão geral, Sistema EVA e Saúde dos sistemas usam a mesma regra, a do banco
 * (eva_cockpit_snapshot e eva_c_level_system_health):
 * - conectado: status "connected" e circuito fechado;
 * - fora do ar: qualquer outro caso (desconectado, com erro ou com o circuito aberto).
 * A tabela chip_warmups NÃO serve para isso: o status dela é uma cópia antiga e não acompanha
 * a conexão real.
 */
export type DeviceRow = {
  id: string;
  status: string | null;
  failure_streak: number | null;
  circuit_open_until: string | null;
};

export type DeviceSummary = { total: number; connected: number; down: number };

export function isDeviceOperating(device: DeviceRow, now: number): boolean {
  if (device.status !== "connected") return false;
  if (device.circuit_open_until && Date.parse(device.circuit_open_until) > now) return false;
  return true;
}

export function summarizeDevices(rows: readonly DeviceRow[], now = Date.now()): DeviceSummary {
  const connected = rows.filter((device) => isDeviceOperating(device, now)).length;
  return { total: rows.length, connected, down: rows.length - connected };
}
