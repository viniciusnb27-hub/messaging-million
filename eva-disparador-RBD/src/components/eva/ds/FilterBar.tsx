import type { ReactNode } from "react";
import { GlassCard } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  CHANNEL_OPTIONS,
  FILTER_ALL,
  FILTER_BAR_DEFAULT,
  PERIOD_OPTIONS,
  STATUS_OPTIONS,
  type FilterBarValue,
  type FilterOption,
} from "./filter-options";

type FieldKey = keyof FilterBarValue;

function Field({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: string;
  options: FilterOption[];
  onChange: (value: string) => void;
}) {
  return (
    <div className="grid min-w-0 gap-1.5 text-xs font-medium text-muted-foreground">
      <span aria-hidden="true">{label}</span>
      <Select value={value} onValueChange={onChange}>
        <SelectTrigger className="h-11 w-full text-sm text-foreground" aria-label={label}>
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {options.map((option) => (
            <SelectItem key={option.value} value={option.value}>
              {option.label}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
    </div>
  );
}

/**
 * Barra de filtros padrão da Diretoria: empresa/produto, período, canal, dono
 * e status. O estado fica com a tela (value/onChange); as opções de empresa e
 * dono vêm da tela, as demais são fixas. `hide` esconde filtros que a tela
 * não usa. Grade de 1 coluna a 375px, 2 em tablet e 5 em 1440px.
 */
export function FilterBar({
  value,
  onChange,
  empresaOptions,
  donoOptions,
  hide = [],
  actions,
  periodOptions = PERIOD_OPTIONS,
  defaults,
  empresaLabel = "Empresa / produto",
  empresaAllLabel = "Todas as empresas",
}: {
  value: FilterBarValue;
  onChange: (next: FilterBarValue) => void;
  empresaOptions: FilterOption[];
  donoOptions: FilterOption[];
  hide?: FieldKey[];
  actions?: ReactNode;
  /** Telas que só fecham por mês (BI, Metas) restringem os períodos. */
  periodOptions?: FilterOption[];
  /** Valor inicial da tela (o "Limpar filtros" volta para ele). Padrão: FILTER_BAR_DEFAULT. */
  defaults?: Partial<FilterBarValue>;
  /** Telas que filtram só por produto trocam o rótulo do primeiro filtro. */
  empresaLabel?: string;
  empresaAllLabel?: string;
}) {
  const set = (key: FieldKey) => (next: string) => onChange({ ...value, [key]: next });
  const withAll = (label: string, options: FilterOption[]) => [
    { value: FILTER_ALL, label },
    ...options,
  ];
  const base: FilterBarValue = { ...FILTER_BAR_DEFAULT, ...defaults };
  const dirty = (Object.keys(base) as FieldKey[]).some(
    (key) => !hide.includes(key) && value[key] !== base[key],
  );
  const reset = () => {
    const next = { ...base };
    for (const key of hide) next[key] = value[key];
    onChange(next);
  };
  return (
    <GlassCard className="p-4" as="div">
      <form
        role="search"
        aria-label="Filtros"
        onSubmit={(event) => event.preventDefault()}
        className="grid gap-3 sm:grid-cols-2 xl:grid-cols-5"
      >
        {hide.includes("empresa") ? null : (
          <Field
            label={empresaLabel}
            value={value.empresa}
            options={withAll(empresaAllLabel, empresaOptions)}
            onChange={set("empresa")}
          />
        )}
        {hide.includes("periodo") ? null : (
          <Field
            label="Período"
            value={value.periodo}
            options={periodOptions}
            onChange={set("periodo")}
          />
        )}
        {hide.includes("canal") ? null : (
          <Field
            label="Canal"
            value={value.canal}
            options={withAll("Todos os canais", CHANNEL_OPTIONS)}
            onChange={set("canal")}
          />
        )}
        {hide.includes("dono") ? null : (
          <Field
            label="Dono"
            value={value.dono}
            options={withAll("Todos os donos", donoOptions)}
            onChange={set("dono")}
          />
        )}
        {hide.includes("status") ? null : (
          <Field
            label="Status do cliente"
            value={value.status}
            options={withAll("Todos os status", STATUS_OPTIONS)}
            onChange={set("status")}
          />
        )}
      </form>
      {dirty || actions ? (
        <div className="mt-3 flex flex-wrap items-center gap-2">
          {dirty ? (
            <Button type="button" variant="ghost" size="sm" onClick={reset}>
              Limpar filtros
            </Button>
          ) : null}
          {actions}
        </div>
      ) : null}
    </GlassCard>
  );
}
