import { Search, X } from "lucide-react";
import { useEffect, useState } from "react";
import { Button } from "../ui";
import {
  centsToInput,
  emptyInventoryFilters,
  inventoryStatusLabels,
  inventoryStatuses,
  isInventoryStatus,
  parseMoneyInput,
  stockAgeBands,
  type InventoryFilters as Filters,
  type StockAgeBand,
} from "./inventory-rules";

function safeMoney(value: string): bigint | null {
  try {
    return parseMoneyInput(value);
  } catch {
    return null;
  }
}

export function InventoryFilters({
  value,
  makes,
  onChange,
}: {
  value: Filters;
  makes: readonly string[];
  onChange: (next: Filters) => void;
}) {
  const [minText, setMinText] = useState(centsToInput(value.minPriceCents));
  const [maxText, setMaxText] = useState(centsToInput(value.maxPriceCents));

  useEffect(() => {
    if (value.minPriceCents === null && value.maxPriceCents === null) {
      setMinText("");
      setMaxText("");
    }
  }, [value.minPriceCents, value.maxPriceCents]);

  const active =
    value.status !== "ALL" ||
    value.make !== "" ||
    value.minPriceCents !== null ||
    value.maxPriceCents !== null ||
    value.stockAge !== "ALL" ||
    value.search !== "";

  return (
    <form
      className="inventory-filters"
      role="search"
      aria-label="Filtros do estoque"
      onSubmit={(event) => event.preventDefault()}
    >
      <label className="search-box inventory-search">
        <Search size={16} aria-hidden="true" />
        <input
          type="search"
          placeholder="Buscar por placa ou modelo"
          aria-label="Buscar por placa ou modelo"
          value={value.search}
          onChange={(event) => onChange({ ...value, search: event.target.value })}
        />
      </label>
      <label className="inventory-filter">
        <span>Status</span>
        <select
          value={value.status}
          onChange={(event) =>
            onChange({
              ...value,
              status: isInventoryStatus(event.target.value) ? event.target.value : "ALL",
            })
          }
        >
          <option value="ALL">Todos</option>
          {inventoryStatuses.map((status) => (
            <option key={status} value={status}>
              {inventoryStatusLabels[status].label}
            </option>
          ))}
        </select>
      </label>
      <label className="inventory-filter">
        <span>Marca</span>
        <select
          value={value.make}
          onChange={(event) => onChange({ ...value, make: event.target.value })}
        >
          <option value="">Todas</option>
          {makes.map((make) => (
            <option key={make} value={make}>
              {make}
            </option>
          ))}
        </select>
      </label>
      <label className="inventory-filter inventory-filter-money">
        <span>Preço de</span>
        <input
          inputMode="decimal"
          placeholder="R$ 0,00"
          value={minText}
          onChange={(event) => {
            setMinText(event.target.value);
            onChange({ ...value, minPriceCents: safeMoney(event.target.value) });
          }}
        />
      </label>
      <label className="inventory-filter inventory-filter-money">
        <span>até</span>
        <input
          inputMode="decimal"
          placeholder="R$ 0,00"
          value={maxText}
          onChange={(event) => {
            setMaxText(event.target.value);
            onChange({ ...value, maxPriceCents: safeMoney(event.target.value) });
          }}
        />
      </label>
      <label className="inventory-filter">
        <span>Dias em estoque</span>
        <select
          value={value.stockAge}
          onChange={(event) => onChange({ ...value, stockAge: event.target.value as StockAgeBand })}
        >
          {stockAgeBands.map((band) => (
            <option key={band.id} value={band.id}>
              {band.label}
            </option>
          ))}
        </select>
      </label>
      {active && (
        <Button type="button" variant="ghost" onClick={() => onChange(emptyInventoryFilters)}>
          <X size={15} aria-hidden="true" /> Limpar
        </Button>
      )}
    </form>
  );
}
