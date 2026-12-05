import { createContext, useContext, useEffect, useState, type ReactNode } from "react";
import { useLocation, useNavigate } from "react-router-dom";
import { Plus, Search } from "lucide-react";
import { PageHeader } from "@/components/eva/primitives";
import { CommandPalette, type PaletteLead } from "@/components/eva/vender/CommandPalette";
import { OpenLeadsBar } from "@/components/eva/vender/OpenLeadsBar";
import { Button } from "@/components/ui/button";
import { useOpenLeads } from "@/lib/eva/vender/open-leads";
import { VENDER_ROUTES } from "@/lib/eva/vender/contract";
import { cn } from "@/lib/utils";

/** Rótulos acessíveis da casca (os testes e o catálogo usam os mesmos textos). */
export const VENDER_SHELL_LABELS = {
  region: "Modo vendedor",
  newSale: "Nova venda",
  newSaleFloating: "Começar nova venda",
  search: "Buscar (Ctrl+K)",
} as const;

/**
 * Cancela o respiro do `<main>` do AppLayout (px-4 py-7 pb-[6.75rem] sm:px-6 lg:px-8 lg:py-8
 * lg:pb-9) e ocupa a altura útil: no celular desconta o cabeçalho (4rem) e a barra inferior da
 * Eva (5.5rem); no desktop, só o cabeçalho (78px). A rolagem fica dentro das colunas da página.
 */
export const VENDER_FULL_HEIGHT_CLASSES =
  "-mx-4 -my-7 -mb-[calc(6.75rem+env(safe-area-inset-bottom))] sm:-mx-6 lg:-mx-8 lg:-my-8 lg:-mb-9 h-[calc(100svh-4rem-5.5rem-env(safe-area-inset-bottom))] lg:h-[calc(100svh-78px)] overflow-hidden";

const PublishSearchLeadsContext = createContext<((leads: readonly PaletteLead[]) => void) | null>(
  null,
);

/** A página entrega à busca (Ctrl+K e o botão da faixa) os clientes que ela já carregou. */
export function usePublishSearchLeads(leads: readonly PaletteLead[]): void {
  const publish = useContext(PublishSearchLeadsContext);
  useEffect(() => {
    if (!publish) return;
    publish(leads);
    return () => publish([]);
  }, [publish, leads]);
}

export type VenderWorkspaceShellProps = {
  /** Nome da tela (Hoje, Conversas, Carteira, Minhas vendas, Campo ou o nome do lead). */
  title: string;
  /** Sobretítulo; padrão "Eva Vende". */
  eyebrow?: string;
  description?: string;
  /** Ações extras, ao lado de Nova venda (só no desktop). */
  actions?: ReactNode;
  /** Altura cheia sem o respiro do `<main>` (cockpit do lead e Conversas). */
  fullHeight?: boolean;
  /** Nova venda; sem a prop, abre a folha de venda nova na tela Hoje (`/vender?nova=1`). */
  onNewSale?: () => void;
  /** Pré-visualização dentro de uma página (catálogo): o botão flutuante não sai da caixa. */
  contained?: boolean;
  children: ReactNode;
};

/**
 * Casca do modo vendedor dentro da casca da Eva (docs/vender/DESIGN-V2.md §2.1). Renderiza
 * dentro do `<main>` do AppLayout: sem sidebar, sem barra inferior e sem cabeçalho próprios.
 * Faixa de contexto, atendimentos abertos, conteúdo e a paleta Ctrl+K montada uma vez.
 */
export function VenderWorkspaceShell({
  title,
  eyebrow = "Eva Vende",
  description,
  actions,
  fullHeight = false,
  onNewSale,
  contained = false,
  children,
}: VenderWorkspaceShellProps) {
  const navigate = useNavigate();
  const { pin } = useOpenLeads();
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [searchLeads, setSearchLeads] = useState<readonly PaletteLead[]>([]);
  // No Campo, a venda nasce em "Venda na porta" (origem e texto próprios): o botão flutuante some.
  const inField = useLocation().pathname.startsWith(VENDER_ROUTES.field);
  const newSale = onNewSale ?? (() => navigate(`${VENDER_ROUTES.home}?nova=1`));

  return (
    <PublishSearchLeadsContext.Provider value={setSearchLeads}>
      <section
        data-vender-shell
        data-full-height={fullHeight ? "true" : undefined}
        aria-label={VENDER_SHELL_LABELS.region}
        className={cn(
          "flex min-w-0 flex-col",
          contained && "relative min-h-[24rem] overflow-hidden rounded-2xl border border-border",
          fullHeight ? VENDER_FULL_HEIGHT_CLASSES : "gap-4",
        )}
      >
        <div
          className={cn(
            "flex shrink-0 items-end justify-between gap-4",
            // Cockpit no celular: a faixa de título cede altura para a conversa.
            fullHeight && "px-4 pt-4 max-lg:hidden sm:px-6 lg:px-8 lg:pt-6",
          )}
        >
          <PageHeader
            eyebrow={eyebrow}
            title={title}
            description={description}
            className="min-w-0 max-lg:[&_p]:hidden"
          />
          <div className="flex shrink-0 items-center gap-2">
            <div className="hidden items-center gap-2 lg:flex">
              {actions}
              <Button type="button" className="min-h-11" onClick={newSale}>
                <Plus className="mr-2 size-4" aria-hidden="true" />
                {VENDER_SHELL_LABELS.newSale}
              </Button>
            </div>
            <Button
              type="button"
              variant="ghost"
              className="size-11 p-0"
              aria-label={VENDER_SHELL_LABELS.search}
              title={VENDER_SHELL_LABELS.search}
              onClick={() => setPaletteOpen(true)}
            >
              <Search className="size-5" aria-hidden="true" />
            </Button>
          </div>
        </div>

        <OpenLeadsBar
          className={cn("shrink-0", fullHeight && "px-4 max-lg:hidden sm:px-6 lg:px-8")}
        />

        <div
          className={cn(
            "min-w-0",
            fullHeight &&
              "min-h-0 flex-1 overflow-y-auto overflow-x-hidden px-4 pb-4 pt-3 sm:px-6 lg:px-8 lg:pb-6",
          )}
        >
          {children}
        </div>

        {/* Celular: Nova venda flutua acima da barra inferior da Eva. Fora das telas de altura
          cheia, onde cobriria a caixa de mensagem e as abas do cockpit. */}
        {fullHeight || inField ? null : (
          <button
            type="button"
            aria-label={VENDER_SHELL_LABELS.newSaleFloating}
            onClick={newSale}
            className={cn(
              "right-4 z-30 inline-flex size-14 items-center justify-center rounded-full bg-primary text-primary-foreground shadow-lg transition-colors hover:bg-primary/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background motion-reduce:transition-none lg:hidden",
              contained
                ? "absolute bottom-4"
                : "fixed bottom-[calc(5.5rem+env(safe-area-inset-bottom))]",
            )}
          >
            <Plus className="size-6" aria-hidden="true" />
          </button>
        )}

        <CommandPalette
          open={paletteOpen}
          onOpenChange={setPaletteOpen}
          leads={searchLeads}
          onNewSale={newSale}
          onOpenLead={(lead) =>
            pin({ leadId: lead.leadId, name: lead.contactName, productCode: lead.productCode })
          }
        />
      </section>
    </PublishSearchLeadsContext.Provider>
  );
}
