import type { PlatformModule } from "@yatta/tenant-config";
import { vehicleRentals, vehicleSales } from "../data/assets-mock-data";

/**
 * Esconde linhas de veículos em tenants sem módulos de veículos (por exemplo,
 * a Cruzeiro do Sul, que usa ativos só para imóveis). No banco esses tenants
 * não têm acordos de veículos; o filtro protege os dados demonstrativos
 * compartilhados de `assets-mock-data.ts`.
 */

const VEHICLE_RELATIONSHIP = /ve[ií]culo|motorista/i;

const VEHICLE_AGREEMENTS = new Set<string>([
  ...vehicleSales.map((row) => row.number),
  ...vehicleRentals.map((row) => row.number),
]);

export function tenantHasVehicles(hasModule: (module: PlatformModule) => boolean): boolean {
  return hasModule("vehicle_sales") || hasModule("vehicle_rentals");
}

export function withoutVehicleCounterparties<T extends { relationship: string }>(
  rows: readonly T[],
): T[] {
  return rows.filter((row) => !VEHICLE_RELATIONSHIP.test(row.relationship));
}

export function withoutVehicleReceivables<T extends { agreement: string; agreementType?: string }>(
  rows: readonly T[],
): T[] {
  return rows.filter(
    (row) =>
      !VEHICLE_AGREEMENTS.has(row.agreement) &&
      row.agreementType !== "VEHICLE_SALE" &&
      row.agreementType !== "VEHICLE_RENTAL",
  );
}
