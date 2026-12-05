import { SlidersHorizontal } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Sheet,
  SheetClose,
  SheetContent,
  SheetFooter,
  SheetHeader,
  SheetTitle,
  SheetTrigger,
} from "@/components/ui/sheet";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import {
  CHANNEL_LABELS,
  LEAD_CHANNELS,
  OWNER_KINDS,
  OWNER_KIND_LABELS,
  type LeadChannel,
  type LeadOwnerKind,
  type LeadOwnershipFilters,
} from "@/lib/eva/lead-ownership";
import { PERIOD_OPTIONS, displayStageName, type PeriodKey } from "@/lib/eva/crm-receita";
import type { CrmLeadBusinessUnit, CrmLeadFilters, Lead, Stage } from "./types";

const ALL = "__all__";

export type CrmFilterSheetProps = {
  filters: CrmLeadFilters;
  onFiltersChange: (next: CrmLeadFilters) => void;
  onProductsChange: (productIds: string[]) => void;
  ownerFilters: LeadOwnershipFilters;
  onOwnerFiltersChange: (next: LeadOwnershipFilters) => void;
  period: PeriodKey;
  onPeriodChange: (next: PeriodKey) => void;
  products: Array<{ id: string; name: string }>;
  businessUnits: CrmLeadBusinessUnit[];
  stages: Stage[];
  sellers: Array<{ id: string; label: string }>;
  owners: Array<{ id: string; kind: LeadOwnerKind; label: string }>;
  showFinance: boolean;
  activeCount: number;
  onClear: () => void;
};

function Field({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="min-w-0 space-y-1.5">
      <Label>{label}</Label>
      {children}
    </div>
  );
}

/** Todos os filtros recolhidos atrás de um botão "Filtrar" (sem textos explicativos). */
export function CrmFilterSheet(props: CrmFilterSheetProps) {
  const { filters, onFiltersChange, ownerFilters, onOwnerFiltersChange } = props;
  const set = (patch: Partial<CrmLeadFilters>) => onFiltersChange({ ...filters, ...patch });
  const ownerValue = ownerFilters.ownerId
    ? `id:${ownerFilters.ownerId}`
    : ownerFilters.ownerKind
      ? `kind:${ownerFilters.ownerKind}`
      : ALL;
  return (
    <Sheet>
      <SheetTrigger asChild>
        <Button type="button" variant="outline" data-testid="crm-filtrar">
          <SlidersHorizontal className="mr-2 h-4 w-4" aria-hidden="true" />
          Filtrar
          {props.activeCount > 0 ? (
            <span
              className="ml-2 inline-flex h-5 min-w-5 items-center justify-center rounded-full bg-primary px-1.5 text-[11px] font-semibold text-primary-foreground"
              aria-label={`${props.activeCount} filtros ativos`}
            >
              {props.activeCount}
            </span>
          ) : null}
        </Button>
      </SheetTrigger>
      <SheetContent className="flex w-full flex-col gap-0 p-0 sm:max-w-md">
        <SheetHeader className="border-b p-4 pr-12 text-left">
          <SheetTitle>Filtrar</SheetTitle>
        </SheetHeader>
        <div className="flex-1 space-y-4 overflow-y-auto p-4" data-testid="crm-filtros">
          <Field label="Etapa">
            <Select
              value={filters.stageId ?? ALL}
              onValueChange={(value) => set({ stageId: value === ALL ? null : value })}
            >
              <SelectTrigger aria-label="Etapa">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>Todas</SelectItem>
                {props.stages.map((stage) => (
                  <SelectItem key={stage.id} value={stage.id}>
                    {displayStageName(stage.name)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          {props.products.length > 0 ? (
            <Field label="Produto">
              <ToggleGroup
                type="multiple"
                variant="outline"
                value={filters.productIds}
                onValueChange={props.onProductsChange}
                aria-label="Filtrar produtos"
                className="flex-wrap justify-start"
              >
                {props.products.map((product) => (
                  <ToggleGroupItem key={product.id} value={product.id} aria-label={product.name}>
                    {product.name}
                  </ToggleGroupItem>
                ))}
              </ToggleGroup>
            </Field>
          ) : null}
          {props.businessUnits.length > 0 ? (
            <Field label="Revenda">
              <div className="flex flex-wrap gap-2">
                <Button
                  type="button"
                  size="sm"
                  variant={filters.businessUnitIds.length === 0 ? "default" : "outline"}
                  onClick={() => set({ businessUnitIds: [] })}
                >
                  Todas
                </Button>
                {props.businessUnits.map((unit) => {
                  const selected = filters.businessUnitIds.includes(unit.id);
                  return (
                    <Button
                      key={unit.id}
                      type="button"
                      size="sm"
                      variant={selected ? "default" : "outline"}
                      aria-pressed={selected}
                      onClick={() =>
                        set({
                          businessUnitIds: selected
                            ? filters.businessUnitIds.filter((id) => id !== unit.id)
                            : [...filters.businessUnitIds, unit.id],
                        })
                      }
                    >
                      {unit.name}
                    </Button>
                  );
                })}
              </div>
            </Field>
          ) : null}
          <Field label="Responsável">
            <Select
              value={filters.sellerId ?? ALL}
              onValueChange={(value) => set({ sellerId: value === ALL ? null : value })}
            >
              <SelectTrigger aria-label="Responsável">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>Todos</SelectItem>
                {props.sellers.map((seller) => (
                  <SelectItem key={seller.id} value={seller.id}>
                    {seller.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          <Field label="Atendido por">
            <Select
              value={filters.attendantType ?? ALL}
              onValueChange={(value) =>
                set({
                  attendantType: value === ALL ? null : (value as CrmLeadFilters["attendantType"]),
                })
              }
            >
              <SelectTrigger aria-label="Atendido por">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>Todos</SelectItem>
                <SelectItem value="ai">Eva</SelectItem>
                <SelectItem value="franchise">Revenda</SelectItem>
                <SelectItem value="assigned">Vendedor ou fila</SelectItem>
              </SelectContent>
            </Select>
          </Field>
          <Field label="Período de entrada">
            <Select
              value={props.period}
              onValueChange={(value) => props.onPeriodChange(value as PeriodKey)}
            >
              <SelectTrigger aria-label="Período de entrada">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {PERIOD_OPTIONS.map((option) => (
                  <SelectItem key={option.key} value={option.key}>
                    {option.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          <Field label="Canal">
            <Select
              value={ownerFilters.channel || ALL}
              onValueChange={(value) =>
                onOwnerFiltersChange({
                  ...ownerFilters,
                  channel: value === ALL ? "" : (value as LeadChannel),
                })
              }
            >
              <SelectTrigger aria-label="Canal">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>Todos</SelectItem>
                {LEAD_CHANNELS.map((channel) => (
                  <SelectItem key={channel} value={channel}>
                    {CHANNEL_LABELS[channel]}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          <Field label="Dono do contato">
            <Select
              value={ownerValue}
              onValueChange={(value) => {
                if (value === ALL) {
                  onOwnerFiltersChange({ ...ownerFilters, ownerKind: "", ownerId: "" });
                } else if (value.startsWith("kind:")) {
                  onOwnerFiltersChange({
                    ...ownerFilters,
                    ownerKind: value.slice(5) as LeadOwnerKind,
                    ownerId: "",
                  });
                } else {
                  onOwnerFiltersChange({ ...ownerFilters, ownerKind: "", ownerId: value.slice(3) });
                }
              }}
            >
              <SelectTrigger aria-label="Dono do contato">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>Todos</SelectItem>
                {OWNER_KINDS.map((kind) => (
                  <SelectItem key={kind} value={`kind:${kind}`}>
                    {kind === "EVA_INTERNO" ? "Direto" : OWNER_KIND_LABELS[kind]}
                  </SelectItem>
                ))}
                {props.owners.map((owner) => (
                  <SelectItem key={owner.id} value={`id:${owner.id}`}>
                    {OWNER_KIND_LABELS[owner.kind]}: {owner.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          <Field label="Situação do lead">
            <Select
              value={filters.lifecycleStatus ?? ALL}
              onValueChange={(value) =>
                set({
                  lifecycleStatus: value === ALL ? null : (value as Lead["lifecycle_status"]),
                })
              }
            >
              <SelectTrigger aria-label="Situação do lead">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>Todas</SelectItem>
                <SelectItem value="active">Ativos</SelectItem>
                <SelectItem value="qualified">Qualificados</SelectItem>
                <SelectItem value="converted">Convertidos</SelectItem>
                <SelectItem value="lost">Perdidos</SelectItem>
                <SelectItem value="archived">Arquivados</SelectItem>
              </SelectContent>
            </Select>
          </Field>
          {props.showFinance ? (
            <Field label="Situação financeira">
              <Select
                value={filters.portfolioStatus ?? ALL}
                onValueChange={(value) =>
                  set({ portfolioStatus: value === ALL ? null : (value as "paid" | "delinquent") })
                }
              >
                <SelectTrigger aria-label="Situação financeira">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value={ALL}>Todas</SelectItem>
                  <SelectItem value="paid">Em dia</SelectItem>
                  <SelectItem value="delinquent">Inadimplente</SelectItem>
                </SelectContent>
              </Select>
            </Field>
          ) : null}
        </div>
        <SheetFooter className="flex-row justify-between gap-2 border-t p-4">
          <Button
            type="button"
            variant="ghost"
            onClick={props.onClear}
            disabled={props.activeCount === 0}
          >
            Limpar filtros
          </Button>
          <SheetClose asChild>
            <Button type="button">Ver resultados</Button>
          </SheetClose>
        </SheetFooter>
      </SheetContent>
    </Sheet>
  );
}
