import { useEffect, useState, type ReactNode } from "react";
import { Dialog, DialogContent, DialogDescription, DialogTitle } from "@/components/ui/dialog";
import { Sheet, SheetContent, SheetDescription, SheetTitle } from "@/components/ui/sheet";
import { cn } from "@/lib/utils";

const DESKTOP_QUERY = "(min-width: 768px)";

/** O botão "Fechar" do Sheet/Dialog shadcn vira alvo de 44 px com foco visível (DESIGN-V1 §8.2). */
const CLOSE_BUTTON =
  "[&>button]:right-2 [&>button]:top-2 [&>button]:flex [&>button]:size-11 [&>button]:items-center [&>button]:justify-center [&>button]:rounded-lg [&>button]:focus-visible:ring-eva-v-action";

function useIsDesktop() {
  const read = () =>
    typeof window !== "undefined" && typeof window.matchMedia === "function"
      ? window.matchMedia(DESKTOP_QUERY).matches
      : false;
  const [desktop, setDesktop] = useState(read);
  useEffect(() => {
    if (typeof window.matchMedia !== "function") return;
    const query = window.matchMedia(DESKTOP_QUERY);
    const onChange = () => setDesktop(query.matches);
    onChange();
    query.addEventListener("change", onChange);
    return () => query.removeEventListener("change", onChange);
  }, []);
  return desktop;
}

export type BottomSheetProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  description?: string;
  children: ReactNode;
  /** Botoes de acao fixos no pe do sheet (ex.: "Salvar"). */
  footer?: ReactNode;
  className?: string;
};

/**
 * Folha de baixo do modo vendedor. No celular sobe do pe da tela (Sheet); no desktop vira
 * dialogo centralizado (Dialog). Mesmo conteudo, mesmo titulo acessivel nos dois.
 */
export function BottomSheet({
  open,
  onOpenChange,
  title,
  description,
  children,
  footer,
  className,
}: BottomSheetProps) {
  const desktop = useIsDesktop();
  // Sem descrição, avisa o Radix que é de propósito; com descrição, ele liga aria-describedby.
  const describedBy = description ? {} : { "aria-describedby": undefined };
  const body = (
    <>
      <div className="space-y-1 pr-10">
        {desktop ? (
          <DialogTitle className="text-base font-semibold">{title}</DialogTitle>
        ) : (
          <SheetTitle className="text-base font-semibold">{title}</SheetTitle>
        )}
        {description ? (
          desktop ? (
            <DialogDescription>{description}</DialogDescription>
          ) : (
            <SheetDescription>{description}</SheetDescription>
          )
        ) : null}
      </div>
      <div className="-mx-1 min-h-0 flex-1 overflow-y-auto px-1">{children}</div>
      {footer ? (
        <div className="-mx-4 flex flex-col gap-2 border-t border-eva-v-border px-4 pt-3 md:mx-0 md:flex-row md:justify-end md:border-0 md:px-0 md:pt-0 [&>*]:min-h-11">
          {footer}
        </div>
      ) : null}
    </>
  );

  if (desktop) {
    return (
      <Dialog open={open} onOpenChange={onOpenChange}>
        <DialogContent
          {...describedBy}
          data-vender-sheet="dialog"
          className={cn(
            "flex max-h-[85dvh] max-w-lg flex-col gap-4 rounded-[1.75rem] border-eva-v-border bg-card motion-reduce:animate-none",
            CLOSE_BUTTON,
            className,
          )}
        >
          {body}
        </DialogContent>
      </Dialog>
    );
  }
  return (
    <Sheet open={open} onOpenChange={onOpenChange}>
      <SheetContent
        side="bottom"
        {...describedBy}
        data-vender-sheet="bottom"
        className={cn(
          "flex max-h-[90dvh] flex-col gap-4 rounded-t-[1.75rem] border-eva-v-border bg-card px-4 pb-[calc(0.75rem+env(safe-area-inset-bottom))] pt-6 motion-reduce:animate-none",
          CLOSE_BUTTON,
          className,
        )}
      >
        <div
          aria-hidden
          className="absolute left-1/2 top-2 h-1 w-9 -translate-x-1/2 rounded-full bg-eva-v-border"
        />
        {body}
      </SheetContent>
    </Sheet>
  );
}
