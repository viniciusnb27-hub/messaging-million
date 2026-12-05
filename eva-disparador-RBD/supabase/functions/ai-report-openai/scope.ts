// Escopo do relatório de IA: só agentes, campanhas e contatos do próprio usuário. Sem imports
// de runtime, para os testes injetarem um cliente falso. Erro de qualquer consulta lança: o
// relatório falha em vez de sair vazio em silêncio.
type QueryResult<Row> = { data: Row[] | null; error: unknown };
export type ScopeQuery = PromiseLike<QueryResult<never>> & {
  select(columns: string): ScopeQuery;
  eq(column: string, value: unknown): ScopeQuery;
  in(column: string, values: unknown[]): ScopeQuery;
  gte(column: string, value: string): ScopeQuery;
  lte(column: string, value: string): ScopeQuery;
  order(column: string, options: { ascending: boolean }): ScopeQuery;
  range(from: number, to: number): ScopeQuery;
};
export type ScopeClient = { from(table: string): ScopeQuery };

export type ReportAgent = { id: string; name: string };
export type ReportCampaign = { id: string; name: string; agent_id: string; created_at: string };
export type ReportBlastContact = {
  id: string;
  campaign_id: string;
  phone: string;
  status: string;
  sent_at: string | null;
  sent_device_id: string | null;
};

export const REPORT_PAGE_SIZE = 1000;
export const REPORT_IN_CHUNK = 200;
export const REPORT_MAX_CONTACTS = 10000;

export class ReportScopeError extends Error {
  constructor(
    readonly step: string,
    override readonly cause: unknown,
  ) {
    super(`report_scope_${step}_failed`);
  }
}

function chunks<T>(items: T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += size) out.push(items.slice(i, i + size));
  return out;
}

async function rows<Row>(step: string, query: ScopeQuery): Promise<Row[]> {
  const { data, error } = (await query) as unknown as QueryResult<Row>;
  if (error) throw new ReportScopeError(step, error);
  return data ?? [];
}

export async function loadReportScope(
  admin: ScopeClient,
  input: { userId: string; campaignsSince: string; fromIso: string; toIso: string },
): Promise<{
  agents: ReportAgent[];
  campaigns: ReportCampaign[];
  blastContacts: ReportBlastContact[];
  truncated: boolean;
}> {
  const agents = await rows<ReportAgent>(
    "agents",
    admin.from("agents").select("id, name").eq("user_id", input.userId),
  );
  const agentIds = agents.map((agent) => agent.id);
  const campaigns: ReportCampaign[] = [];
  for (const ids of chunks(agentIds, REPORT_IN_CHUNK)) {
    for (let offset = 0; ; offset += REPORT_PAGE_SIZE) {
      const page = await rows<ReportCampaign>(
        "campaigns",
        admin
          .from("blast_campaigns")
          .select("id, name, agent_id, created_at")
          .in("agent_id", ids)
          .gte("created_at", input.campaignsSince)
          .order("id", { ascending: true })
          .range(offset, offset + REPORT_PAGE_SIZE - 1),
      );
      campaigns.push(...page);
      if (page.length < REPORT_PAGE_SIZE) break;
    }
  }
  const blastContacts: ReportBlastContact[] = [];
  let truncated = false;
  outer: for (const ids of chunks(
    campaigns.map((campaign) => campaign.id),
    REPORT_IN_CHUNK,
  )) {
    for (let offset = 0; ; offset += REPORT_PAGE_SIZE) {
      const page = await rows<ReportBlastContact>(
        "contacts",
        admin
          .from("blast_contacts")
          .select("id, campaign_id, phone, status, sent_at, sent_device_id")
          .in("campaign_id", ids)
          .gte("sent_at", input.fromIso)
          .lte("sent_at", input.toIso)
          .eq("status", "sent")
          .order("id", { ascending: true })
          .range(offset, offset + REPORT_PAGE_SIZE - 1),
      );
      for (const contact of page) {
        if (blastContacts.length >= REPORT_MAX_CONTACTS) {
          truncated = true;
          break outer;
        }
        blastContacts.push(contact);
      }
      if (page.length < REPORT_PAGE_SIZE) break;
    }
  }
  return { agents, campaigns, blastContacts, truncated };
}
