import { Bot, Clock, UserRound } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import type { LeadAttribution } from "@/lib/eva/lead-ownership";
import { moneyBRL, simpleChannel, simpleOwner, timeInStage } from "@/lib/eva/crm-receita";
import { StageStatusMenu } from "./StageStatusMenu";
import type { Lead, Stage } from "./types";

/** Uma linha da lista: já com os textos prontos, os mesmos dados do quadro. */
export type CrmListRow = {
  lead: Lead;
  stage: Stage | undefined;
  /** UM status por linha: a etapa do funil ou o status do cliente. */
  statusLabel: string;
  responsible: string;
  isEva: boolean;
  product: string;
  since: string | undefined;
  attribution: LeadAttribution | null;
};

type Props = {
  rows: CrmListRow[];
  stages: Stage[];
  selectedIds: ReadonlySet<string>;
  onToggleSelect: (leadId: string) => void;
  onToggleAll: (leadIds: string[], select: boolean) => void;
  onLeadClick: (lead: Lead) => void;
  onChangeStage: (lead: Lead, stage: Stage) => void;
};

function Responsible({ row }: { row: CrmListRow }) {
  return (
    <span className="inline-flex items-center gap-1.5">
      {row.isEva ? (
        <Bot className="h-3.5 w-3.5 text-primary" aria-hidden="true" />
      ) : (
        <UserRound className="h-3.5 w-3.5 text-muted-foreground" aria-hidden="true" />
      )}
      {row.responsible}
    </span>
  );
}

export function CrmLeadList({
  rows,
  stages,
  selectedIds,
  onToggleSelect,
  onToggleAll,
  onLeadClick,
  onChangeStage,
}: Props) {
  if (!rows.length) {
    return (
      <div className="flex min-h-64 items-center justify-center rounded-lg border border-dashed p-6 text-center text-sm text-muted-foreground">
        Nenhum contato nesta visão. Ajuste os filtros para ver outros.
      </div>
    );
  }
  const ids = rows.map((row) => row.lead.id);
  const allSelected = ids.every((id) => selectedIds.has(id));
  const someSelected = !allSelected && ids.some((id) => selectedIds.has(id));

  return (
    <div data-testid="crm-lista">
      {/* Celular: um cartão por lead, sem rolagem lateral. */}
      <ul className="space-y-2 md:hidden" data-testid="crm-lista-celular">
        {rows.map((row) => {
          const time = timeInStage(row.since);
          return (
            <li key={row.lead.id} data-testid="crm-linha" className="rounded-lg border bg-card p-3">
              <div className="flex items-start gap-2">
                <Checkbox
                  checked={selectedIds.has(row.lead.id)}
                  onCheckedChange={() => onToggleSelect(row.lead.id)}
                  aria-label={`Selecionar ${row.lead.contact_name}`}
                  className="mt-1"
                />
                <button
                  type="button"
                  className="min-w-0 flex-1 text-left"
                  onClick={() => onLeadClick(row.lead)}
                >
                  <span className="block truncate font-medium">{row.lead.contact_name}</span>
                  <span className="block truncate text-xs text-muted-foreground">
                    {row.product}
                  </span>
                </button>
                <StageStatusMenu
                  leadName={row.lead.contact_name}
                  current={row.stage}
                  label={row.statusLabel}
                  stages={stages}
                  onChange={(stage) => onChangeStage(row.lead, stage)}
                />
              </div>
              <div className="mt-2 flex flex-wrap items-center gap-x-3 gap-y-1 pl-6 text-xs text-muted-foreground">
                <span className="font-semibold text-foreground">
                  {row.lead.value === null ? "Sem valor" : moneyBRL.format(row.lead.value)}
                </span>
                {time ? (
                  <span className="inline-flex items-center gap-1">
                    <Clock className="h-3 w-3" aria-hidden="true" />
                    {time}
                  </span>
                ) : null}
                <Responsible row={row} />
              </div>
            </li>
          );
        })}
      </ul>

      <div className="hidden overflow-x-auto rounded-lg border bg-card md:block">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead className="w-10">
                <Checkbox
                  checked={allSelected ? true : someSelected ? "indeterminate" : false}
                  onCheckedChange={() => onToggleAll(ids, !allSelected)}
                  aria-label="Selecionar todos"
                />
              </TableHead>
              <TableHead>Contato</TableHead>
              <TableHead>Status</TableHead>
              <TableHead>Responsável</TableHead>
              <TableHead>Canal</TableHead>
              <TableHead>Dono</TableHead>
              <TableHead>Na etapa há</TableHead>
              <TableHead className="text-right">Valor</TableHead>
              <TableHead className="w-24" />
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((row) => {
              const owner = simpleOwner(row.attribution);
              return (
                <TableRow
                  key={row.lead.id}
                  data-testid="crm-linha"
                  data-state={selectedIds.has(row.lead.id) ? "selected" : undefined}
                >
                  <TableCell>
                    <Checkbox
                      checked={selectedIds.has(row.lead.id)}
                      onCheckedChange={() => onToggleSelect(row.lead.id)}
                      aria-label={`Selecionar ${row.lead.contact_name}`}
                    />
                  </TableCell>
                  <TableCell>
                    <button
                      type="button"
                      className="block max-w-72 text-left"
                      onClick={() => onLeadClick(row.lead)}
                    >
                      <span className="block truncate font-medium">{row.lead.contact_name}</span>
                      <span className="block truncate text-xs text-muted-foreground">
                        {row.product}
                      </span>
                    </button>
                  </TableCell>
                  <TableCell>
                    <StageStatusMenu
                      leadName={row.lead.contact_name}
                      current={row.stage}
                      label={row.statusLabel}
                      stages={stages}
                      onChange={(stage) => onChangeStage(row.lead, stage)}
                    />
                  </TableCell>
                  <TableCell className="text-sm">
                    <Responsible row={row} />
                  </TableCell>
                  <TableCell className="text-sm">{simpleChannel(row.attribution)}</TableCell>
                  <TableCell className="text-sm">
                    <span className="block">{owner.title}</span>
                    {owner.detail ? (
                      <span className="block text-xs text-muted-foreground">{owner.detail}</span>
                    ) : null}
                  </TableCell>
                  <TableCell className="text-sm text-muted-foreground">
                    {timeInStage(row.since) || "—"}
                  </TableCell>
                  <TableCell className="text-right font-medium">
                    {row.lead.value === null ? (
                      <span className="text-muted-foreground">—</span>
                    ) : (
                      moneyBRL.format(row.lead.value)
                    )}
                  </TableCell>
                  <TableCell>
                    <Button variant="ghost" size="sm" onClick={() => onLeadClick(row.lead)}>
                      Abrir
                    </Button>
                  </TableCell>
                </TableRow>
              );
            })}
          </TableBody>
        </Table>
      </div>
    </div>
  );
}
