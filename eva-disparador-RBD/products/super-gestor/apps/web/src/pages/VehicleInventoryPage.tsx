import { Plus } from "lucide-react";
import { useCallback, useMemo, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { formatBRL } from "@yatta/domain";
import { Button, Card, EmptyState, Skeleton } from "../components/ui";
import { InventoryFilters } from "../components/vehicles/InventoryFilters";
import { VehicleCard } from "../components/vehicles/VehicleCard";
import { VehicleDetail } from "../components/vehicles/VehicleDetail";
import { useVehicleInventory, type InventoryVehicle } from "../components/vehicles/inventory-data";
import {
  distinctMakes,
  emptyInventoryFilters,
  filterInventory,
  type InventoryFilters as Filters,
} from "../components/vehicles/inventory-rules";
import { env } from "../lib/env";
import "../components/vehicles/vehicles.css";

export interface InventorySummary {
  available: number;
  reserved: number;
  listedValueCents: bigint;
  averageDays: number;
}

/** Resumo do estoque ativo (disponível + reservado). */
export function summarizeInventory(vehicles: readonly InventoryVehicle[]): InventorySummary {
  const inStock = vehicles.filter(
    (vehicle) =>
      vehicle.inventoryStatus === "DISPONIVEL" || vehicle.inventoryStatus === "RESERVADO",
  );
  const totalDays = inStock.reduce((total, vehicle) => total + vehicle.daysInStock, 0);
  return {
    available: inStock.filter((vehicle) => vehicle.inventoryStatus === "DISPONIVEL").length,
    reserved: inStock.filter((vehicle) => vehicle.inventoryStatus === "RESERVADO").length,
    listedValueCents: inStock.reduce(
      (total, vehicle) => total + (vehicle.listedPriceCents ?? 0n),
      0n,
    ),
    averageDays: inStock.length ? Math.round(totalDays / inStock.length) : 0,
  };
}

export function VehicleInventoryPage() {
  const inventory = useVehicleInventory();
  const [params, setParams] = useSearchParams();
  const [filters, setFilters] = useState<Filters>(emptyInventoryFilters);
  const selectedId = params.get("veiculo");

  const vehicles = useMemo(() => inventory.data ?? [], [inventory.data]);
  const makes = useMemo(() => distinctMakes(vehicles), [vehicles]);
  const visible = useMemo(() => filterInventory(vehicles, filters), [vehicles, filters]);
  const summary = useMemo(() => summarizeInventory(vehicles), [vehicles]);
  const selected = vehicles.find((vehicle) => vehicle.id === selectedId) ?? null;

  const open = useCallback(
    (id: string) => {
      const next = new URLSearchParams(params);
      next.set("veiculo", id);
      setParams(next, { replace: false });
    },
    [params, setParams],
  );
  const close = useCallback(() => {
    const next = new URLSearchParams(params);
    next.delete("veiculo");
    setParams(next, { replace: true });
  }, [params, setParams]);

  return (
    <div className="page-stack">
      {env.useMocks && (
        <div className="demo-notice" role="note">
          Modo demonstração: veículos, preços e fotos são fictícios.
        </div>
      )}
      <Card
        title="Estoque de veículos"
        description="Preços, margem estimada, tempo em estoque, reservas e fotos da revenda."
        action={
          <Link to="/operacoes/nova?tipo=vehicle">
            <Button>
              <Plus size={16} aria-hidden="true" /> Cadastrar veículo
            </Button>
          </Link>
        }
      >
        <dl className="inventory-summary" aria-label="Resumo do estoque">
          <div>
            <dt>Disponíveis</dt>
            <dd>{summary.available}</dd>
          </div>
          <div>
            <dt>Reservados</dt>
            <dd>{summary.reserved}</dd>
          </div>
          <div>
            <dt>Valor anunciado em estoque</dt>
            <dd>{formatBRL(summary.listedValueCents)}</dd>
          </div>
          <div>
            <dt>Média de dias em estoque</dt>
            <dd>{summary.averageDays}</dd>
          </div>
        </dl>

        <InventoryFilters value={filters} makes={makes} onChange={setFilters} />

        {inventory.isLoading ? (
          <div className="vehicle-grid" aria-busy="true">
            {Array.from({ length: 4 }, (_, index) => (
              <Skeleton key={index} className="vehicle-gallery-skeleton" />
            ))}
          </div>
        ) : inventory.isError ? (
          <EmptyState
            title="Não foi possível carregar o estoque"
            description="Tente de novo em instantes. Se continuar, fale com o suporte."
          />
        ) : !vehicles.length ? (
          <EmptyState
            title="Nenhum veículo no estoque"
            description="Cadastre o primeiro veículo para ele aparecer aqui."
          />
        ) : !visible.length ? (
          <EmptyState
            title="Nenhum veículo encontrado"
            description="Ajuste os filtros ou a busca."
          />
        ) : (
          <>
            <p className="inventory-result-count" aria-live="polite">
              {visible.length} de {vehicles.length} veículos
            </p>
            <ul className="vehicle-grid">
              {visible.map((vehicle) => (
                <li key={vehicle.id}>
                  <VehicleCard
                    vehicle={vehicle}
                    selected={vehicle.id === selectedId}
                    onOpen={open}
                  />
                </li>
              ))}
            </ul>
          </>
        )}
      </Card>
      {selected && <VehicleDetail vehicle={selected} onClose={close} />}
    </div>
  );
}
