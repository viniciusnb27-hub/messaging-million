import { useEffect, useId, useMemo, useState } from "react";
import { useNavigate } from "react-router-dom";
import { BriefcaseBusiness, CirclePlus, Search, UserRound, UsersRound } from "lucide-react";
import { Dialog, DialogContent, DialogDescription, DialogTitle } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { cn } from "@/lib/utils";
import { useOpenLeads } from "@/lib/eva/vender/open-leads";
import {
  VENDER_ROUTES,
  venderLeadHref,
  type LeadCardModel,
  type OpenLeadPin,
} from "@/lib/eva/vender/contract";

type PaletteItem = {
  id: string;
  group: "Comandos" | "Atendimentos abertos" | "Clientes";
  label: string;
  hint?: string;
  icon: typeof Search;
  run: () => void;
};

function normalize(text: string): string {
  return text.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
}

/** O que a busca precisa de um cliente (cartões do Hoje ou linhas da carteira). */
export type PaletteLead = Pick<
  LeadCardModel,
  "leadId" | "contactName" | "contactNumber" | "productCode"
>;

export type CommandPaletteProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  leads: readonly PaletteLead[];
  onNewSale: () => void;
  /** Chamado ao escolher um lead (registra o pin). */
  onOpenLead?: (lead: Pick<PaletteLead, "leadId" | "contactName" | "productCode">) => void;
};

/** Ctrl/Cmd+K: busca atendimentos abertos, leads do Hoje e comandos. */
export function CommandPalette({
  open,
  onOpenChange,
  leads,
  onNewSale,
  onOpenLead,
}: CommandPaletteProps) {
  const navigate = useNavigate();
  const { pins } = useOpenLeads();
  const inputId = useId();
  const listId = useId();
  const [query, setQuery] = useState("");
  const [active, setActive] = useState(0);

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        onOpenChange(!open);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open, onOpenChange]);

  useEffect(() => {
    if (open) {
      setQuery("");
      setActive(0);
    }
  }, [open]);

  const items = useMemo<PaletteItem[]>(() => {
    const close = () => onOpenChange(false);
    const goLead = (lead: {
      leadId: string;
      name: string;
      productCode: LeadCardModel["productCode"];
    }) => {
      onOpenLead?.({ leadId: lead.leadId, contactName: lead.name, productCode: lead.productCode });
      close();
      navigate(venderLeadHref(lead.leadId, "conversa"));
    };
    const commands: PaletteItem[] = [
      {
        id: "cmd-nova-venda",
        group: "Comandos",
        label: "Nova venda",
        hint: "Abre o passo a passo",
        icon: CirclePlus,
        run: () => {
          close();
          onNewSale();
        },
      },
      {
        id: "cmd-vendas",
        group: "Comandos",
        label: "Ir para Vendas",
        icon: BriefcaseBusiness,
        run: () => {
          close();
          navigate(VENDER_ROUTES.sales);
        },
      },
      {
        id: "cmd-carteira",
        group: "Comandos",
        label: "Carteira",
        hint: "Clientes e pós-venda",
        icon: UsersRound,
        run: () => {
          close();
          navigate(VENDER_ROUTES.customers);
        },
      },
    ];
    const pinItems: PaletteItem[] = pins.map((pin: OpenLeadPin) => ({
      id: `pin-${pin.leadId}`,
      group: "Atendimentos abertos" as const,
      label: pin.name,
      icon: UserRound,
      run: () => goLead(pin),
    }));
    const pinned = new Set(pins.map((pin) => pin.leadId));
    const leadItems = leads
      .filter((lead) => !pinned.has(lead.leadId))
      .map((lead) => ({
        id: `lead-${lead.leadId}`,
        group: "Clientes" as const,
        label: lead.contactName,
        hint: lead.contactNumber ?? undefined,
        icon: UserRound,
        run: () =>
          goLead({ leadId: lead.leadId, name: lead.contactName, productCode: lead.productCode }),
      }));
    const all = [...pinItems, ...leadItems, ...commands];
    const needle = normalize(query.trim());
    if (!needle) return all;
    return all.filter((item) => normalize(`${item.label} ${item.hint ?? ""}`).includes(needle));
  }, [pins, leads, query, navigate, onNewSale, onOpenChange, onOpenLead]);

  const safeActive = items.length === 0 ? -1 : Math.min(active, items.length - 1);

  const onKeyDown = (event: React.KeyboardEvent) => {
    if (event.key === "ArrowDown") {
      event.preventDefault();
      setActive((value) => (items.length === 0 ? 0 : (value + 1) % items.length));
    } else if (event.key === "ArrowUp") {
      event.preventDefault();
      setActive((value) => (items.length === 0 ? 0 : (value - 1 + items.length) % items.length));
    } else if (event.key === "Enter" && safeActive >= 0) {
      event.preventDefault();
      items[safeActive]?.run();
    }
  };

  let lastGroup = "";

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="top-[20%] max-w-lg translate-y-0 gap-3 p-4">
        <DialogTitle>Buscar</DialogTitle>
        <DialogDescription>
          Encontre um atendimento aberto, um contato de hoje ou um comando.
        </DialogDescription>
        <div className="space-y-1">
          <Label htmlFor={inputId} className="sr-only">
            Buscar contato ou comando
          </Label>
          <Input
            id={inputId}
            autoFocus
            role="combobox"
            aria-expanded="true"
            aria-controls={listId}
            aria-activedescendant={safeActive >= 0 ? items[safeActive]?.id : undefined}
            placeholder="Nome do cliente, telefone ou comando"
            value={query}
            onChange={(event) => {
              setQuery(event.target.value);
              setActive(0);
            }}
            onKeyDown={onKeyDown}
            className="min-h-11 bg-eva-v-surface-sunken"
          />
        </div>
        <ul id={listId} role="listbox" aria-label="Resultados" className="max-h-72 overflow-y-auto">
          {items.length === 0 ? (
            <li className="p-3 text-sm text-muted-foreground">
              Nada encontrado. Tente outro nome ou use "Nova venda".
            </li>
          ) : (
            items.map((item, index) => {
              const showGroup = item.group !== lastGroup;
              lastGroup = item.group;
              const Icon = item.icon;
              return (
                <li key={item.id} role="presentation">
                  {showGroup ? (
                    <p className="px-3 pb-1 pt-2 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                      {item.group}
                    </p>
                  ) : null}
                  <div
                    id={item.id}
                    role="option"
                    aria-selected={index === safeActive}
                    tabIndex={-1}
                    className={cn(
                      "flex min-h-11 cursor-pointer items-center gap-3 rounded-[0.9rem] px-3 text-sm",
                      index === safeActive
                        ? "bg-eva-v-action-soft text-foreground"
                        : "text-foreground",
                    )}
                    onMouseEnter={() => setActive(index)}
                    onClick={item.run}
                  >
                    <Icon className="h-4 w-4 shrink-0 text-muted-foreground" aria-hidden="true" />
                    <span className="truncate">{item.label}</span>
                    {item.hint ? (
                      <span className="ml-auto truncate text-xs text-muted-foreground">
                        {item.hint}
                      </span>
                    ) : null}
                  </div>
                </li>
              );
            })
          )}
        </ul>
      </DialogContent>
    </Dialog>
  );
}
