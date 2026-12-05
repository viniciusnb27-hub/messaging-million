export type EvaSupervisorCommercialSeller = {
  userId: string;
  name: string;
  teamId: string | null;
  teamName: string | null;
  openLeads: number;
  productionCents: number;
  targetCents: number | null;
  attainmentPercent: number | null;
  overdueActions: number | null;
  dueSoonActions: number | null;
  activeCustomers: number | null;
  salesCount: number | null;
};

export type EvaSupervisorCommercialTeam = {
  id: string;
  name: string;
};

export type EvaSupervisorCommercialTotals = {
  targetCents: number;
  actualCents: number;
  attainmentPercent: number;
  openLeads: number;
  overdueActions: number | null;
  dueSoonActions: number | null;
  activeCustomers: number | null;
  salesCount: number | null;
};

export type EvaSupervisorCommercialView = {
  periodMonth: string | null;
  generatedAt: string | null;
  teams: EvaSupervisorCommercialTeam[];
  sellers: EvaSupervisorCommercialSeller[];
  totals: EvaSupervisorCommercialTotals;
};

export type EvaSupervisorCustomer = {
  id: string;
  name: string;
  sellerUserId: string | null;
  sellerName: string | null;
  lifecycleStatus: string | null;
  nextActionAt: string | null;
  opportunityValueCents: number | null;
  updatedAt: string | null;
};

export type EvaSupervisorCustomerListView = {
  items: EvaSupervisorCustomer[];
  nextCursor: string | null;
  generatedAt: string | null;
};

type UnknownRecord = Record<string, unknown>;

function record(value: unknown): UnknownRecord | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as UnknownRecord)
    : null;
}

function text(value: unknown) {
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

function number(value: unknown) {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

function firstText(source: UnknownRecord, ...keys: string[]) {
  for (const key of keys) {
    const value = text(source[key]);
    if (value) return value;
  }
  return null;
}

function firstNumber(source: UnknownRecord, ...keys: string[]) {
  for (const key of keys) {
    const value = number(source[key]);
    if (value !== null) return value;
  }
  return null;
}

function optionalSum(values: Array<number | null>) {
  const available = values.filter((value): value is number => value !== null);
  return available.length ? available.reduce((sum, value) => sum + value, 0) : null;
}

function normalizeTeam(value: unknown): EvaSupervisorCommercialTeam | null {
  const source = record(value);
  if (!source) return null;
  const id = firstText(source, "id", "teamId", "team_id");
  if (!id) return null;
  return {
    id,
    name: firstText(source, "name", "teamName", "team_name") ?? "Equipe comercial",
  };
}

function normalizeSeller(
  value: unknown,
  team: EvaSupervisorCommercialTeam | null,
): EvaSupervisorCommercialSeller | null {
  const source = record(value);
  if (!source) return null;
  const userId = firstText(source, "userId", "user_id", "sellerUserId", "seller_user_id");
  if (!userId) return null;
  const teamId = firstText(source, "teamId", "team_id") ?? team?.id ?? null;
  const teamName = firstText(source, "teamName", "team_name") ?? team?.name ?? null;

  return {
    userId,
    name: firstText(source, "name", "sellerName", "seller_name") ?? "Vendedora",
    teamId,
    teamName,
    openLeads: firstNumber(source, "openLeads", "open_leads") ?? 0,
    productionCents: firstNumber(source, "productionCents", "production_cents") ?? 0,
    targetCents: firstNumber(source, "targetCents", "target_cents"),
    attainmentPercent: firstNumber(source, "attainmentPercent", "attainment_percent"),
    overdueActions: firstNumber(source, "overdueActions", "overdue_actions"),
    dueSoonActions: firstNumber(source, "dueSoonActions", "due_soon_actions"),
    activeCustomers: firstNumber(source, "activeCustomers", "active_customers"),
    salesCount: firstNumber(source, "salesCount", "sales_count"),
  };
}

/**
 * Frontend projection for Terra's scoped commercial contract. It accepts the
 * current single-team payload and the additive multi-team shape without ever
 * consulting a global CRM, organization or finance source.
 */
export function normalizeEvaSupervisorCommercialSummary(
  value: unknown,
): EvaSupervisorCommercialView {
  const source = record(value) ?? {};
  const rootTeam = normalizeTeam(source.team);
  const teamRecords = Array.isArray(source.teams) ? source.teams : [];
  const teams = teamRecords
    .map(normalizeTeam)
    .filter((team): team is EvaSupervisorCommercialTeam => Boolean(team));
  if (!teams.length && rootTeam) teams.push(rootTeam);

  const nestedSellers = teamRecords.flatMap((teamValue) => {
    const teamSource = record(teamValue);
    const team = normalizeTeam(teamValue);
    const sellers = teamSource && Array.isArray(teamSource.sellers) ? teamSource.sellers : [];
    return sellers
      .map((seller) => normalizeSeller(seller, team))
      .filter((seller): seller is EvaSupervisorCommercialSeller => Boolean(seller));
  });
  const rootSellers = Array.isArray(source.sellers)
    ? source.sellers
        .map((seller) => normalizeSeller(seller, rootTeam))
        .filter((seller): seller is EvaSupervisorCommercialSeller => Boolean(seller))
    : [];
  const sellers = nestedSellers.length ? nestedSellers : rootSellers;
  const totals = record(source.totals) ?? {};

  return {
    periodMonth: firstText(source, "periodMonth", "period_month"),
    generatedAt: firstText(source, "generatedAt", "generated_at"),
    teams,
    sellers,
    totals: {
      targetCents:
        firstNumber(totals, "targetCents", "target_cents") ??
        firstNumber(source, "targetCents", "target_cents") ??
        0,
      actualCents:
        firstNumber(totals, "actualCents", "actual_cents") ??
        firstNumber(source, "actualCents", "actual_cents") ??
        0,
      attainmentPercent:
        firstNumber(totals, "attainmentPercent", "attainment_percent") ??
        firstNumber(source, "attainmentPercent", "attainment_percent") ??
        0,
      openLeads:
        firstNumber(totals, "openLeads", "open_leads") ??
        sellers.reduce((sum, seller) => sum + seller.openLeads, 0),
      overdueActions:
        firstNumber(totals, "overdueActions", "overdue_actions") ??
        optionalSum(sellers.map((seller) => seller.overdueActions)),
      dueSoonActions:
        firstNumber(totals, "dueSoonActions", "due_soon_actions") ??
        optionalSum(sellers.map((seller) => seller.dueSoonActions)),
      activeCustomers:
        firstNumber(totals, "activeCustomers", "active_customers") ??
        optionalSum(sellers.map((seller) => seller.activeCustomers)),
      salesCount:
        firstNumber(totals, "salesCount", "sales_count") ??
        optionalSum(sellers.map((seller) => seller.salesCount)),
    },
  };
}

function normalizeCustomer(value: unknown): EvaSupervisorCustomer | null {
  const source = record(value);
  if (!source) return null;
  const id = firstText(source, "id", "customerId", "customer_id", "leadId", "lead_id");
  if (!id) return null;

  return {
    id,
    name: firstText(source, "name", "contactName", "contact_name") ?? "Cliente",
    sellerUserId: firstText(source, "sellerUserId", "seller_user_id", "assignedSellerId"),
    sellerName: firstText(source, "sellerName", "seller_name", "assignedSellerName"),
    lifecycleStatus: firstText(source, "lifecycleStatus", "lifecycle_status", "status"),
    nextActionAt: firstText(source, "nextActionAt", "next_action_at"),
    opportunityValueCents: firstNumber(source, "opportunityValueCents", "opportunity_value_cents"),
    updatedAt: firstText(source, "updatedAt", "updated_at"),
  };
}

export function normalizeEvaSupervisorCustomerList(value: unknown): EvaSupervisorCustomerListView {
  const source = record(value) ?? {};
  const values = Array.isArray(source.items)
    ? source.items
    : Array.isArray(source.customers)
      ? source.customers
      : [];

  return {
    items: values
      .map(normalizeCustomer)
      .filter((customer): customer is EvaSupervisorCustomer => Boolean(customer)),
    nextCursor: firstText(source, "nextCursor", "next_cursor"),
    generatedAt: firstText(source, "generatedAt", "generated_at"),
  };
}
