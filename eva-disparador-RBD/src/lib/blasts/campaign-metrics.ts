export type CampaignMetricContact = {
  campaign_id: string;
  status: string | null;
  lead_id: string | null;
};

export type CampaignMetricLead = {
  id: string;
  lifecycle_status: string | null;
};

export type CampaignMetrics = {
  total: number;
  sent: number;
  remaining: number;
  replies: number;
  closedCustomers: number;
  progress: number;
};

/**
 * A reply is also a confirmed dispatch. A closed customer is deliberately
 * CRM-provenance only: the linked lead must be marked `won`; it is never
 * inferred from a provider receipt or a message status.
 */
export function summarizeCampaignMetrics(
  totalContacts: number | null | undefined,
  contacts: CampaignMetricContact[],
  leads: CampaignMetricLead[],
): CampaignMetrics {
  const total = Math.max(0, totalContacts ?? contacts.length);
  const sent = contacts.filter((contact) =>
    ["sent", "replied"].includes(contact.status ?? ""),
  ).length;
  const replies = contacts.filter((contact) => contact.status === "replied").length;
  const dispatchedLeadIds = new Set(
    contacts
      .filter((contact) => ["sent", "replied"].includes(contact.status ?? ""))
      .map((contact) => contact.lead_id)
      .filter(Boolean),
  );
  const closedCustomers = leads.filter(
    (lead) => dispatchedLeadIds.has(lead.id) && lead.lifecycle_status === "won",
  ).length;
  return {
    total,
    sent,
    remaining: Math.max(0, total - sent),
    replies,
    closedCustomers,
    progress: total > 0 ? Math.min(100, (sent / total) * 100) : 0,
  };
}

/** Uma linha de eva_blast_campaign_metrics (contagens já feitas no banco). */
export type CampaignMetricCounts = {
  campaign_id: string;
  sent: number | string | null;
  replies: number | string | null;
  closed_customers: number | string | null;
};

/**
 * Mesma regra de summarizeCampaignMetrics, mas a partir das contagens do banco:
 * a tela não baixa mais um contato por linha (com disparo em massa isso passava do limite).
 */
export function summarizeCampaignMetricCounts(
  totalContacts: number | null | undefined,
  counts: CampaignMetricCounts | undefined,
): CampaignMetrics {
  const sent = Number(counts?.sent ?? 0);
  const total = Math.max(0, totalContacts ?? sent);
  return {
    total,
    sent,
    remaining: Math.max(0, total - sent),
    replies: Number(counts?.replies ?? 0),
    closedCustomers: Number(counts?.closed_customers ?? 0),
    progress: total > 0 ? Math.min(100, (sent / total) * 100) : 0,
  };
}
