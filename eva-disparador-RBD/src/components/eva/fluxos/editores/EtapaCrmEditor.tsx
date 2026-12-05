import { groupStagesByBlock, FUNNEL_LOCK_HINT } from "@/lib/eva/funil-mobimedical";
import { Aviso } from "./campo";
import type { EditorProps } from "./tipos";

export function EtapaCrmEditor({ config, onChange, erros, dados }: EditorProps) {
  const escolhida = String(config.funnel_key ?? "");
  const grupos = groupStagesByBlock(
    dados.etapas.map((e) => ({
      ...e,
      funnel_block: e.funnel_block as never,
      position: e.position,
    })),
  );
  return (
    <div className="space-y-4">
      <p className="text-sm text-muted-foreground">
        Para qual etapa do funil o contato vai quando chegar aqui.
      </p>
      {dados.etapas.length === 0 ? <Aviso>Nenhuma etapa do funil encontrada.</Aviso> : null}
      <div role="radiogroup" aria-label="Etapa do funil" className="space-y-4">
        {grupos.map((g) => (
          <div key={g.label} className="space-y-1.5">
            <p className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
              {g.label}
            </p>
            {g.stages.map((e) => {
              const travada = e.funnel_mode === "AUTOMATICA";
              return (
                <label
                  key={e.funnel_key}
                  className={`flex items-center justify-between gap-3 rounded-md border px-3 py-2 text-sm ${
                    escolhida === e.funnel_key ? "border-primary bg-primary/5" : ""
                  } ${travada ? "opacity-60" : "cursor-pointer hover:bg-muted/50"}`}
                >
                  <span className="flex items-center gap-2">
                    <input
                      type="radio"
                      name="etapa-crm"
                      value={e.funnel_key}
                      checked={escolhida === e.funnel_key}
                      disabled={travada}
                      onChange={() => onChange({ ...config, funnel_key: e.funnel_key })}
                    />
                    {e.name}
                  </span>
                  {travada ? (
                    <span className="text-xs text-muted-foreground">{FUNNEL_LOCK_HINT}</span>
                  ) : null}
                </label>
              );
            })}
          </div>
        ))}
      </div>
      {erros.funnel_key ? (
        <p role="alert" className="text-xs text-destructive">
          {erros.funnel_key}
        </p>
      ) : null}
    </div>
  );
}
