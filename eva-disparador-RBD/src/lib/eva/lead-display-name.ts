import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";

/**
 * Nome exibido do lead (só exibição, nada é gravado). `crm_leads.contact_name` vem do pushName do
 * WhatsApp (ex.: "Freemobi - Intermediação"); o nome de cadastro que a Eva captura na conversa fica
 * em `conversations.lead_data.name`. Havendo nome de cadastro, ele vence; o pushName é a reserva.
 */
export function nomeDeCadastro(leadData: unknown): string | null {
  if (!leadData || typeof leadData !== "object" || Array.isArray(leadData)) return null;
  const raw = (leadData as Record<string, unknown>).name;
  if (typeof raw !== "string") return null;
  const name = raw.trim();
  if (name.length < 2 || /^[\d\s()+-]+$/.test(name) || name.includes("@")) return null;
  return name;
}

export function nomeDeExibicaoDoLead(
  contactName: string | null | undefined,
  registeredName: string | null | undefined,
): string {
  return registeredName?.trim() || contactName?.trim() || "Sem nome";
}

type Db = {
  from(name: string): {
    select(columns: string): {
      in(column: string, values: string[]): PromiseLike<{ data: unknown }>;
    };
  };
};

/** Nome de cadastro por lead (id do lead -> nome). Vazio quando desligado ou sem leitura. */
export function useNomesDeCadastro(leadIds: readonly string[], enabled: boolean) {
  const key = leadIds.join(",");
  const query = useQuery({
    queryKey: ["lead-nome-cadastro", key],
    enabled: enabled && leadIds.length > 0,
    staleTime: 60_000,
    retry: false,
    queryFn: async () => {
      const db = supabase as unknown as Db;
      const chunk = <T>(list: T[], size = 60) =>
        Array.from({ length: Math.ceil(list.length / size) }, (_, i) =>
          list.slice(i * size, i * size + size),
        );
      const leads: Array<{ id: string; conversation_id: string | null }> = [];
      for (const part of chunk(leadIds.slice(0, 600) as string[])) {
        const res = (await db.from("crm_leads").select("id, conversation_id").in("id", part))
          .data as Array<{ id: string; conversation_id: string | null }> | null;
        leads.push(...(res ?? []));
      }
      const conversationIds = [...new Set(leads.map((l) => l.conversation_id).filter(Boolean))];
      const out = new Map<string, string>();
      const nameByConversation = new Map<string, string | null>();
      for (const part of chunk(conversationIds as string[])) {
        const res = (await db.from("conversations").select("id, lead_data").in("id", part))
          .data as Array<{ id: string; lead_data: unknown }> | null;
        for (const c of res ?? []) nameByConversation.set(c.id, nomeDeCadastro(c.lead_data));
      }
      for (const lead of leads) {
        const name = lead.conversation_id ? nameByConversation.get(lead.conversation_id) : null;
        if (name) out.set(lead.id, name);
      }
      return out;
    },
  });
  return query.data ?? new Map<string, string>();
}
