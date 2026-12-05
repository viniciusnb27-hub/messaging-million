import type { FluxoGraph } from "@/lib/eva/fluxos/types";

/** Objetivos que tiram o lead do fluxo sozinhos (settings.sai_quando do motor). */
export const SAIDAS_AUTOMATICAS = [
  { chave: "pagou", rotulo: "Pagou" },
  { chave: "respondeu", rotulo: "Respondeu" },
  { chave: "agendou", rotulo: "Agendou consulta" },
  { chave: "sair", rotulo: "Pediu para sair" },
  { chave: "cancelou", rotulo: "Cancelou" },
] as const;

export function saidasDoGrafo(graph: FluxoGraph): string[] {
  const s = graph.settings?.sai_quando;
  return Array.isArray(s) ? s : [];
}

export function comSaidas(graph: FluxoGraph, saidas: string[]): FluxoGraph {
  return { ...graph, settings: { ...graph.settings, sai_quando: saidas } };
}

/** "Sai do fluxo quando…": o lead que atingir o objetivo deixa de receber os próximos passos. */
export function SaidaAutomatica({
  graph,
  onChange,
}: {
  graph: FluxoGraph;
  onChange: (graph: FluxoGraph) => void;
}) {
  const atuais = saidasDoGrafo(graph);
  const alternar = (chave: string) =>
    onChange(
      comSaidas(
        graph,
        atuais.includes(chave) ? atuais.filter((c) => c !== chave) : [...atuais, chave],
      ),
    );
  return (
    <fieldset
      data-testid="fluxo-saida-automatica"
      className="flex flex-wrap items-center gap-x-4 gap-y-2 border-b border-border/50 px-4 py-3"
    >
      <legend className="sr-only">Sai do fluxo quando</legend>
      <span className="text-xs font-semibold text-foreground">Sai do fluxo quando:</span>
      {SAIDAS_AUTOMATICAS.map((s) => (
        <label key={s.chave} className="flex items-center gap-1.5 text-xs text-muted-foreground">
          <input
            type="checkbox"
            checked={atuais.includes(s.chave)}
            onChange={() => alternar(s.chave)}
          />
          {s.rotulo}
        </label>
      ))}
    </fieldset>
  );
}
