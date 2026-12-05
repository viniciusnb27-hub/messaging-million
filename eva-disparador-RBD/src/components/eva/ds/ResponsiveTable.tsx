import type { ReactNode } from "react";
import { GlassCard } from "@/components/eva/primitives";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { cn } from "@/lib/utils";
import { EmptyDataState } from "./States";

export type ResponsiveColumn<T> = {
  key: string;
  header: string;
  /** Como a célula aparece (tabela e cartão). */
  cell: (row: T) => ReactNode;
  /** A coluna principal vira o título do cartão no celular. */
  primary?: boolean;
  /** Some do cartão do celular (fica só na tabela). */
  hideOnCard?: boolean;
  className?: string;
};

/**
 * Tabela que vira lista de cartões abaixo de `md` (celular). Uma definição de
 * colunas serve aos dois formatos; a coluna `primary` é o título do cartão.
 */
export function ResponsiveTable<T>({
  columns,
  rows,
  getRowKey,
  empty,
  caption,
}: {
  columns: ResponsiveColumn<T>[];
  rows: T[];
  getRowKey: (row: T) => string;
  empty?: ReactNode;
  caption: string;
}) {
  if (rows.length === 0) {
    return (
      <>{empty ?? <EmptyDataState description="Nenhum registro para os filtros escolhidos." />}</>
    );
  }
  const primary = columns.find((column) => column.primary) ?? columns[0];
  const secondary = columns.filter((column) => column !== primary && !column.hideOnCard);
  return (
    <>
      <ul className="space-y-3 md:hidden" aria-label={caption}>
        {rows.map((row) => (
          <li key={getRowKey(row)}>
            <GlassCard as="article" className="space-y-3 p-4">
              <div className="text-base font-semibold text-foreground">{primary.cell(row)}</div>
              <dl className="grid grid-cols-2 gap-x-4 gap-y-2 text-sm">
                {secondary.map((column) => (
                  <div key={column.key} className="min-w-0">
                    <dt className="text-xs text-muted-foreground">{column.header}</dt>
                    <dd className="truncate text-foreground">{column.cell(row)}</dd>
                  </div>
                ))}
              </dl>
            </GlassCard>
          </li>
        ))}
      </ul>
      <GlassCard className="hidden overflow-hidden md:block">
        <Table>
          <caption className="sr-only">{caption}</caption>
          <TableHeader>
            <TableRow>
              {columns.map((column) => (
                <TableHead key={column.key} className={cn(column.className)}>
                  {column.header}
                </TableHead>
              ))}
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((row) => (
              <TableRow key={getRowKey(row)}>
                {columns.map((column) => (
                  <TableCell key={column.key} className={cn(column.className)}>
                    {column.cell(row)}
                  </TableCell>
                ))}
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </GlassCard>
    </>
  );
}
