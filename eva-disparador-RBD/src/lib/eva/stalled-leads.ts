import { evaRpc } from "@/integrations/supabase/rpc";
import { num, rec, str } from "@/lib/eva/json-parse";

export type StalledLead = {
  touchId: string;
  channel: string;
  campaign: string | null;
  receivedAt: string;
  minutesWaiting: number;
  reasonCode: string;
  reasonLabel: string;
};

export function parseStalledLeads(raw: unknown): StalledLead[] {
  const list = Array.isArray(raw) ? raw : [];
  return list.map((item) => {
    const r = rec(item);
    return {
      touchId: String(r.touch_id ?? ""),
      channel: String(r.channel ?? ""),
      campaign: str(r.campaign),
      receivedAt: String(r.received_at ?? ""),
      minutesWaiting: num(r.minutes_waiting),
      reasonCode: String(r.reason_code ?? ""),
      reasonLabel: str(r.reason_label) ?? "Motivo não informado",
    };
  });
}

/** "42 min", "3 h", "2 dias": quanto tempo o lead está esperando a primeira mensagem. */
export function waitingText(minutes: number): string {
  if (minutes < 60) return `${minutes} min`;
  if (minutes < 1440) return `${Math.floor(minutes / 60)} h`;
  const days = Math.floor(minutes / 1440);
  return days === 1 ? "1 dia" : `${days} dias`;
}

export async function fetchStalledLeads(
  empresaId: string,
  from: Date,
  to: Date,
): Promise<StalledLead[]> {
  const { data, error } = await evaRpc("eva_acquisition_stalled_leads", {
    p_empresa_id: empresaId,
    p_from: from.toISOString(),
    p_to: to.toISOString(),
  });
  if (error) throw new Error(error.message);
  return parseStalledLeads(data);
}
