import { CalendarClock, Camera, Car, Gauge } from "lucide-react";
import { formatBRL } from "@yatta/domain";
import { Badge } from "../ui";
import type { InventoryVehicle } from "./inventory-data";
import { formatBasisPoints, inventoryStatusLabels } from "./inventory-rules";

export function stockAgeTone(days: number): "success" | "warning" | "danger" {
  if (days > 90) return "danger";
  if (days > 60) return "warning";
  return "success";
}

export function formatMileage(km: number): string {
  return `${new Intl.NumberFormat("pt-BR").format(km)} km`;
}

export function VehiclePhotoFallback({ label }: { label: string }) {
  return (
    <div className="vehicle-photo-fallback" role="img" aria-label={`Sem foto: ${label}`}>
      <Car size={34} aria-hidden="true" />
      <span>Sem foto</span>
    </div>
  );
}

export function VehicleCard({
  vehicle,
  selected,
  onOpen,
}: {
  vehicle: InventoryVehicle;
  selected: boolean;
  onOpen: (id: string) => void;
}) {
  const status = inventoryStatusLabels[vehicle.inventoryStatus];
  const title = `${vehicle.make} ${vehicle.model}`;
  const marginNegative = (vehicle.estimatedMarginCents ?? 0n) < 0n;

  return (
    <article className={`vehicle-card${selected ? " is-selected" : ""}`}>
      <button
        type="button"
        className="vehicle-card-button"
        onClick={() => onOpen(vehicle.id)}
        aria-label={`Abrir ${title} ${vehicle.modelYear}`}
      >
        <div className="vehicle-card-photo">
          {vehicle.coverPhotoUrl ? (
            <img src={vehicle.coverPhotoUrl} alt={`${title} ${vehicle.modelYear}`} loading="lazy" />
          ) : (
            <VehiclePhotoFallback label={title} />
          )}
          <span className="vehicle-card-status">
            <Badge tone={status.tone}>{status.label}</Badge>
          </span>
          {vehicle.photoCount > 0 && (
            <span className="vehicle-card-photo-count">
              <Camera size={13} aria-hidden="true" /> {vehicle.photoCount}
            </span>
          )}
        </div>
        <div className="vehicle-card-body">
          <div className="vehicle-card-title">
            <strong>{title}</strong>
            <span>
              {vehicle.trim ?? vehicle.name} · {vehicle.manufactureYear}/{vehicle.modelYear}
            </span>
          </div>
          <div className="vehicle-card-price">
            {vehicle.listedPriceCents === null ? "Sem preço" : formatBRL(vehicle.listedPriceCents)}
          </div>
          <dl className="vehicle-card-facts">
            <div>
              <dt>
                <Gauge size={13} aria-hidden="true" /> Km
              </dt>
              <dd>{formatMileage(vehicle.mileage)}</dd>
            </div>
            <div>
              <dt>Placa</dt>
              <dd>{vehicle.plateMasked ?? "—"}</dd>
            </div>
            <div>
              <dt>Margem</dt>
              <dd className={marginNegative ? "is-negative" : undefined}>
                {formatBasisPoints(vehicle.estimatedMarginBasisPoints)}
              </dd>
            </div>
          </dl>
          <div className="vehicle-card-footer">
            <Badge tone={stockAgeTone(vehicle.daysInStock)}>
              <CalendarClock size={12} aria-hidden="true" /> {vehicle.daysInStock}{" "}
              {vehicle.daysInStock === 1 ? "dia" : "dias"} em estoque
            </Badge>
            {vehicle.inventoryStatus === "RESERVADO" && vehicle.reservedCustomer && (
              <span className="vehicle-card-reserved">Para {vehicle.reservedCustomer}</span>
            )}
          </div>
        </div>
      </button>
    </article>
  );
}
