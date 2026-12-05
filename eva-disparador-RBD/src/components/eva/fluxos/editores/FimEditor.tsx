import { RESULTADOS_FIM } from "@/lib/eva/fluxos/tipos-no";
import { Campo, classeSelect } from "./campo";
import type { EditorProps } from "./tipos";

export function FimEditor({ config, onChange, erros }: EditorProps) {
  return (
    <Campo id="fim-resultado" rotulo="Como o contato termina" erro={erros.resultado}>
      <select
        id="fim-resultado"
        className={classeSelect}
        value={String(config.resultado ?? "")}
        onChange={(e) => onChange({ ...config, resultado: e.target.value })}
      >
        <option value="">Escolha…</option>
        {RESULTADOS_FIM.map((r) => (
          <option key={r.valor} value={r.valor}>
            {r.rotulo}
          </option>
        ))}
      </select>
    </Campo>
  );
}
