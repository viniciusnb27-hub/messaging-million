import { evaRpc } from "@/integrations/supabase/rpc";
import { formatPatientPhone } from "@/lib/patient-phone-format";

// "Telefone confirmado na LSX" (20261031250100). Depois da consulta de degustação a EVA lê o
// cadastro do paciente na LSX; o telefone de lá fica num campo separado e NUNCA troca o telefone
// de login/WhatsApp. O banco decide se diverge (eva_clinic_lsx_cadastro_phone, RLS da ficha);
// este módulo só lê e formata.

export type LsxConfirmedPhone = {
  phone: string;
  differsFromWhatsapp: boolean;
  confirmedAt: string | null;
};

export function parseLsxConfirmedPhone(value: unknown): LsxConfirmedPhone | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  if (typeof row.lsxPhone !== "string" || !/^\d{10,13}$/.test(row.lsxPhone)) return null;
  return {
    phone: row.lsxPhone,
    differsFromWhatsapp: row.differsFromWhatsapp === true,
    confirmedAt: typeof row.confirmedAt === "string" ? row.confirmedAt : null,
  };
}

/** Lê o telefone confirmado na LSX do lead; sem leitura (sem acesso ou sem dado) devolve null. */
export async function fetchLsxConfirmedPhone(leadId: string): Promise<LsxConfirmedPhone | null> {
  const { data, error } = await evaRpc("eva_clinic_lsx_cadastro_phone", { p_lead_id: leadId });
  if (error) return null;
  return parseLsxConfirmedPhone(data);
}

/** "(41) 99234-5678" a partir do número guardado (com ou sem 55). */
export function formatLsxPhone(phone: string): string {
  return formatPatientPhone(phone.length > 11 ? `+${phone}` : phone);
}
