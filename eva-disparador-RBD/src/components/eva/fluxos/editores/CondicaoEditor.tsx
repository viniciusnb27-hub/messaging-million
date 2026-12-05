import { Input } from "@/components/ui/input";
import { CAMPOS_CONDICAO, OPERADORES } from "@/lib/eva/fluxos/tipos-no";
import { Aviso, Campo, classeSelect } from "./campo";
import type { EditorProps } from "./tipos";

export function CondicaoEditor({ config, onChange, erros, dados }: EditorProps) {
  const campo = String(config.campo ?? "");
  const booleano = campo === "respondeu" || campo === "pagou" || campo === "consultou";
  const set = (patch: Record<string, unknown>) => onChange({ ...config, ...patch });

  return (
    <div className="space-y-4">
      <Campo id="condicao-campo" rotulo="Conferir" erro={erros.campo}>
        <select
          id="condicao-campo"
          className={classeSelect}
          value={campo}
          onChange={(e) =>
            set({
              campo: e.target.value,
              valor: e.target.value === "respondeu" || e.target.value === "pagou" ? "sim" : "",
              operador:
                e.target.value === "respondeu" || e.target.value === "pagou"
                  ? "igual"
                  : config.operador,
            })
          }
        >
          <option value="">Escolha…</option>
          {CAMPOS_CONDICAO.map((c) => (
            <option key={c.valor} value={c.valor}>
              {c.rotulo}
            </option>
          ))}
        </select>
      </Campo>
      <Campo id="condicao-operador" rotulo="Comparação" erro={erros.operador}>
        <select
          id="condicao-operador"
          className={classeSelect}
          value={String(config.operador ?? "")}
          disabled={booleano}
          onChange={(e) => set({ operador: e.target.value })}
        >
          <option value="">Escolha…</option>
          {OPERADORES.map((o) => (
            <option key={o.valor} value={o.valor}>
              {o.rotulo}
            </option>
          ))}
        </select>
      </Campo>
      <Campo id="condicao-valor" rotulo="Valor" erro={erros.valor}>
        {booleano ? (
          <select
            id="condicao-valor"
            className={classeSelect}
            value={String(config.valor ?? "sim")}
            onChange={(e) => set({ valor: e.target.value })}
          >
            <option value="sim">Sim</option>
            <option value="nao">Não</option>
          </select>
        ) : campo === "etapa" && dados.etapas.length ? (
          <select
            id="condicao-valor"
            className={classeSelect}
            value={String(config.valor ?? "")}
            onChange={(e) => set({ valor: e.target.value })}
          >
            <option value="">Escolha a etapa…</option>
            {dados.etapas.map((e) => (
              <option key={e.funnel_key} value={e.funnel_key}>
                {e.name}
              </option>
            ))}
          </select>
        ) : campo === "produto" && dados.produtos.length ? (
          <select
            id="condicao-valor"
            className={classeSelect}
            value={String(config.valor ?? "")}
            onChange={(e) => set({ valor: e.target.value })}
          >
            <option value="">Escolha o produto…</option>
            {dados.produtos.map((p) => (
              <option key={p.id} value={p.id}>
                {p.nome}
              </option>
            ))}
          </select>
        ) : (
          <Input
            id="condicao-valor"
            type={campo === "vidas" || campo === "nota" ? "number" : "text"}
            min={campo === "vidas" ? 1 : campo === "nota" ? 0 : undefined}
            value={String(config.valor ?? "")}
            onChange={(e) => set({ valor: e.target.value })}
          />
        )}
      </Campo>
      <Aviso>Este passo tem duas saídas no desenho: Sim (a condição vale) e Não (não vale).</Aviso>
    </div>
  );
}
