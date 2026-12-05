import { useState } from "react";
import { History } from "lucide-react";
import { Button } from "@/components/ui/button";
import type { VersionRow } from "@/lib/eva/agentes-unificados";

const when = (iso: string | null) =>
  iso ? new Date(iso).toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" }) : "";

/** Histórico de versões com "Voltar para esta" (em dois toques, para não voltar sem querer). */
export function VersionList({
  versions,
  busy,
  onRestore,
}: {
  versions: VersionRow[];
  busy: boolean;
  onRestore: (version: number) => void;
}) {
  const [confirming, setConfirming] = useState<number | null>(null);
  if (versions.length === 0) {
    return (
      <p className="text-sm text-muted-foreground" data-testid="versoes-vazio">
        Ainda não há versões. A primeira edição guarda o texto atual como “Texto original”.
      </p>
    );
  }
  const current = versions[0].version;
  return (
    <ul className="space-y-2" data-testid="versoes">
      {versions.map((v) => (
        <li
          key={v.version}
          className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-border/60 px-3 py-2"
        >
          <div className="min-w-0 text-sm">
            <span className="inline-flex items-center gap-1.5 font-medium">
              <History className="size-3.5 text-muted-foreground" />
              Versão {v.version}
              {v.version === current ? (
                <span className="text-xs font-normal text-muted-foreground">(atual)</span>
              ) : null}
            </span>
            <p className="text-xs text-muted-foreground">
              {when(v.createdAt)}
              {v.note ? ` · ${v.note}` : ""}
            </p>
          </div>
          {v.version === current ? null : confirming === v.version ? (
            <div className="flex gap-2">
              <Button
                size="sm"
                disabled={busy}
                onClick={() => {
                  setConfirming(null);
                  onRestore(v.version);
                }}
              >
                Confirmar
              </Button>
              <Button size="sm" variant="ghost" onClick={() => setConfirming(null)}>
                Cancelar
              </Button>
            </div>
          ) : (
            <Button
              size="sm"
              variant="outline"
              disabled={busy}
              onClick={() => setConfirming(v.version)}
            >
              Voltar para esta
            </Button>
          )}
        </li>
      ))}
    </ul>
  );
}
