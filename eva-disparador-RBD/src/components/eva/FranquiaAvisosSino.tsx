import { Bell } from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import {
  FLAG_FRANQUIA_AVISO,
  tituloAviso,
  useMarcarAvisoLido,
  useMeusAvisos,
} from "@/lib/eva/franquia-unidade-client";
import { hasEvaV11Flag, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

/** Sino de avisos do vendedor da franquia (lead novo ou redistribuído). Só com a flag da F8. */
export function FranquiaAvisosSino({
  context,
}: {
  context: EvaV11RuntimeContext | null | undefined;
}) {
  const ativo = hasEvaV11Flag(context, FLAG_FRANQUIA_AVISO);
  const empresaId = context?.empresaId ?? null;
  const avisos = useMeusAvisos(empresaId, ativo);
  const lido = useMarcarAvisoLido(empresaId);
  if (!ativo || !avisos.data?.enabled) return null;
  const lista = avisos.data.avisos ?? [];

  return (
    <Popover>
      <PopoverTrigger asChild>
        <Button
          type="button"
          variant="outline"
          size="icon"
          className="relative size-10 rounded-xl border-border/70 bg-card/78 text-muted-foreground hover:bg-accent hover:text-foreground"
          aria-label={
            lista.length ? `Avisos da unidade: ${lista.length} novos` : "Avisos da unidade"
          }
        >
          <Bell className="size-4" aria-hidden="true" />
          {lista.length ? (
            <span className="absolute -right-1 -top-1 grid min-w-5 place-items-center rounded-full bg-primary px-1 text-[11px] font-semibold text-primary-foreground">
              {lista.length}
            </span>
          ) : null}
        </Button>
      </PopoverTrigger>
      <PopoverContent align="end" className="w-80 p-2">
        {lista.length ? (
          <ul className="space-y-1">
            {lista.map((aviso) => (
              <li key={aviso.avisoId} className="rounded-lg p-2 text-sm hover:bg-accent">
                <p className="font-medium">{tituloAviso(aviso.tipo)}</p>
                <p className="text-muted-foreground">{aviso.lead}</p>
                <div className="mt-1 flex gap-3 text-xs">
                  <Link to="/inbox" className="text-primary hover:underline">
                    Abrir conversas
                  </Link>
                  <button
                    type="button"
                    className="text-muted-foreground hover:underline"
                    disabled={lido.isPending}
                    onClick={() => lido.mutate(aviso.avisoId)}
                  >
                    Marcar como lido
                  </button>
                </div>
              </li>
            ))}
          </ul>
        ) : (
          <p className="p-2 text-sm text-muted-foreground">Nenhum aviso novo.</p>
        )}
      </PopoverContent>
    </Popover>
  );
}
