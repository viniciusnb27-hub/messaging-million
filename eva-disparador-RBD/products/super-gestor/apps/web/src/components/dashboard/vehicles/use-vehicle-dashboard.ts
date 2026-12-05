import { useQuery } from "@tanstack/react-query";
import { useTenantRuntime } from "../../../config/TenantRuntime";
import { env } from "../../../lib/env";
import { supabase } from "../../../lib/supabase";
import { buildMockVehicleDashboard } from "./vehicle-dashboard-mock";
import {
  emptyAging,
  isAgingBucketCode,
  sortOverdueCustomers,
  todayIn,
  type AgingBucketSummary,
  type OverdueCustomer,
  type UpcomingDue,
  type VehicleDashboardData,
} from "./vehicle-dashboard-metrics";

type Row = Record<string, unknown>;

function cents(value: unknown): bigint {
  if (typeof value === "bigint") return value;
  if (typeof value === "number" && Number.isFinite(value)) return BigInt(Math.trunc(value));
  if (typeof value === "string" && /^-?\d+$/.test(value.trim())) return BigInt(value.trim());
  return 0n;
}

function int(value: unknown): number {
  const parsed = typeof value === "string" ? Number(value) : value;
  return typeof parsed === "number" && Number.isFinite(parsed) ? Math.trunc(parsed) : 0;
}

function decimalOrNull(value: unknown): number | null {
  if (value == null) return null;
  const parsed = typeof value === "string" ? Number(value) : value;
  return typeof parsed === "number" && Number.isFinite(parsed) ? parsed : null;
}

function text(value: unknown, fallback = "—"): string {
  return typeof value === "string" && value.length > 0 ? value : fallback;
}

function optionalText(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null;
}

async function loadOrganizationId(slug: string): Promise<string> {
  const { data, error } = await supabase
    .from("organizations")
    .select("id")
    .eq("slug", slug)
    .maybeSingle();
  if (error) throw error;
  const organization = data as { id?: unknown } | null;
  if (!organization || typeof organization.id !== "string") {
    throw new Error("Parceiro não encontrado para este ambiente.");
  }
  return organization.id;
}

async function single(view: string, organizationId: string): Promise<Row> {
  const response = (await supabase
    .from(view)
    .select("*")
    .eq("organization_id", organizationId)
    .maybeSingle()) as { data: Row | null; error: Error | null };
  if (response.error) throw response.error;
  return response.data ?? {};
}

async function list(
  view: string,
  organizationId: string,
  order: { column: string; ascending: boolean }[],
  limit?: number,
): Promise<Row[]> {
  let query = supabase.from(view).select("*").eq("organization_id", organizationId);
  for (const item of order) query = query.order(item.column, { ascending: item.ascending });
  if (limit) query = query.limit(limit);
  const { data, error } = await query;
  if (error) throw error;
  return (data ?? []) as Row[];
}

export function mapAgingRows(rows: readonly Row[]): AgingBucketSummary[] {
  return emptyAging().map((bucket) => {
    const row = rows.find((item) => item.bucket === bucket.code);
    if (!row) return bucket;
    return {
      ...bucket,
      installments: int(row.installments),
      customers: int(row.customers),
      balanceCents: cents(row.balance_cents),
      saleBalanceCents: cents(row.sale_balance_cents),
      rentBalanceCents: cents(row.rent_balance_cents),
    };
  });
}

export function mapUpcomingRow(row: Row): UpcomingDue {
  return {
    id: text(row.id, ""),
    scheduleType: row.schedule_type === "VEHICLE_RENT" ? "VEHICLE_RENT" : "VEHICLE_SALE",
    agreementNumber: text(row.agreement_number),
    counterpartyId: text(row.counterparty_id, ""),
    customerAccountId: optionalText(row.customer_account_id),
    customer: text(row.customer, "Cliente"),
    asset: text(row.asset),
    sequence: int(row.sequence),
    installmentCount: row.installment_count == null ? null : int(row.installment_count),
    dueDate: text(row.due_date, ""),
    daysUntilDue: int(row.days_until_due),
    balanceCents: cents(row.balance_cents),
  };
}

export function mapOverdueCustomerRow(row: Row): OverdueCustomer {
  return {
    counterpartyId: text(row.counterparty_id, ""),
    customerAccountId: optionalText(row.customer_account_id),
    customer: text(row.customer, "Cliente"),
    agreementNumbers: text(row.agreement_numbers, ""),
    overdueInstallments: int(row.overdue_installments),
    overdueBalanceCents: cents(row.overdue_balance_cents),
    updatedAmountCents: cents(row.updated_amount_cents),
    maxDaysLate: int(row.max_days_late),
    agingBucket: isAgingBucketCode(row.aging_bucket) ? row.aging_bucket : null,
    oldestDueDate: text(row.oldest_due_date, ""),
  };
}

async function fetchVehicleDashboard(slug: string): Promise<VehicleDashboardData> {
  const organizationId = await loadOrganizationId(slug);
  const [portfolio, aging, sales, fleet, overdueRentals, upcoming, topOverdue] = await Promise.all([
    single("app_vehicle_dashboard_portfolio", organizationId),
    list("app_vehicle_dashboard_aging", organizationId, [
      { column: "sort_order", ascending: true },
    ]),
    single("app_vehicle_dashboard_sales_month", organizationId),
    single("app_vehicle_dashboard_fleet", organizationId),
    single("app_vehicle_dashboard_overdue_rentals", organizationId),
    list(
      "app_vehicle_dashboard_upcoming",
      organizationId,
      [
        { column: "due_date", ascending: true },
        { column: "customer", ascending: true },
      ],
      10,
    ),
    list(
      "app_vehicle_dashboard_overdue_customers",
      organizationId,
      [
        { column: "max_days_late", ascending: false },
        { column: "overdue_balance_cents", ascending: false },
      ],
      8,
    ),
  ]);

  return {
    referenceDate: text(portfolio.reference_date, todayIn()),
    portfolio: {
      saleToMatureInstallments: int(portfolio.sale_to_mature_installments),
      saleToMatureBalanceCents: cents(portfolio.sale_to_mature_balance_cents),
      saleToMaturePrincipalCents: cents(portfolio.sale_to_mature_principal_cents),
      saleToMatureInterestCents: cents(portfolio.sale_to_mature_interest_cents),
      saleOpenContracts: int(portfolio.sale_open_contracts),
      rentToMatureBalanceCents: cents(portfolio.rent_to_mature_balance_cents),
      overdueInstallments: int(portfolio.overdue_installments),
      overdueBalanceCents: cents(portfolio.overdue_balance_cents),
      openBalanceCents: cents(portfolio.open_balance_cents),
      receivedMonthCents: cents(portfolio.received_month_cents),
      receivedMonthPayments: int(portfolio.received_month_payments),
    },
    aging: mapAgingRows(aging),
    sales: {
      salesCount: int(sales.sales_count),
      salesTotalCents: cents(sales.sales_total_cents),
      cashSalesCount: int(sales.cash_sales_count),
      cashSalesTotalCents: cents(sales.cash_sales_total_cents),
      installmentSalesCount: int(sales.installment_sales_count),
      installmentSalesTotalCents: cents(sales.installment_sales_total_cents),
      downPaymentCents: cents(sales.down_payment_cents),
      financedPrincipalCents: cents(sales.financed_principal_cents),
      averageTicketCents: cents(sales.average_ticket_cents),
      averageMonthlyRateBasisPoints: decimalOrNull(sales.average_monthly_rate_basis_points),
      weightedMonthlyRateBasisPoints: decimalOrNull(sales.weighted_monthly_rate_basis_points),
    },
    fleet: {
      fleetTotal: int(fleet.fleet_total),
      rented: int(fleet.rented),
      available: int(fleet.available),
      reserved: int(fleet.reserved),
      maintenance: int(fleet.maintenance),
      occupancyBasisPoints: int(fleet.occupancy_basis_points),
      activeRentals: int(fleet.active_rentals),
      activeWeeklyRentals: int(fleet.active_weekly_rentals),
      weeklyContractedCents: cents(fleet.weekly_contracted_cents),
    },
    overdueRentals: {
      overdueContracts: int(overdueRentals.overdue_contracts),
      overdueDrivers: int(overdueRentals.overdue_drivers),
      overdueInstallments: int(overdueRentals.overdue_installments),
      overdueBalanceCents: cents(overdueRentals.overdue_balance_cents),
      maxDaysLate: int(overdueRentals.max_days_late),
    },
    upcoming: upcoming.map(mapUpcomingRow),
    topOverdue: sortOverdueCustomers(topOverdue.map(mapOverdueCustomerRow)),
  };
}

export function useVehicleDashboard() {
  const { tenant } = useTenantRuntime();
  return useQuery({
    queryKey: ["vehicle-dashboard", tenant.slug, env.useMocks],
    queryFn: async (): Promise<VehicleDashboardData> => {
      if (env.useMocks) return buildMockVehicleDashboard(todayIn());
      return fetchVehicleDashboard(tenant.slug);
    },
  });
}
