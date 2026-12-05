import { Aviso, Campo, classeSelect } from "./campo";
import type { EditorProps } from "./tipos";

export function DestinoHumano({
  config,
  onChange,
  erros,
  dados,
  prefixo,
}: Pick<EditorProps, "config" | "onChange" | "erros" | "dados"> & { prefixo: string }) {
  const fila = String(config.fila ?? "");
  const vendedor = String(config.vendedor ?? "");
  const modo = vendedor ? "vendedor" : "fila";
  return (
    <div className="space-y-3">
      <Campo id={`${prefixo}-modo`} rotulo="Quem recebe">
        <select
          id={`${prefixo}-modo`}
          className={classeSelect}
          value={modo}
          onChange={(e) =>
            e.target.value === "fila"
              ? onChange({ ...config, vendedor: undefined, fila: dados.filas[0]?.id ?? "" })
              : onChange({ ...config, fila: undefined, vendedor: dados.vendedores[0]?.id ?? "" })
          }
        >
          <option value="fila">Uma fila</option>
          <option value="vendedor">Um vendedor</option>
        </select>
      </Campo>
      {modo === "fila" ? (
        <Campo id={`${prefixo}-fila`} rotulo="Fila" erro={erros.fila}>
          {dados.filas.length ? (
            <select
              id={`${prefixo}-fila`}
              className={classeSelect}
              value={fila}
              onChange={(e) => onChange({ ...config, fila: e.target.value })}
            >
              <option value="">Escolha a fila…</option>
              {dados.filas.map((f) => (
                <option key={f.id} value={f.id}>
                  {f.nome}
                </option>
              ))}
            </select>
          ) : (
            <input
              id={`${prefixo}-fila`}
              className={classeSelect}
              placeholder="Nome da fila"
              value={fila}
              onChange={(e) => onChange({ ...config, fila: e.target.value })}
            />
          )}
        </Campo>
      ) : (
        <Campo id={`${prefixo}-vendedor`} rotulo="Vendedor" erro={erros.fila}>
          <select
            id={`${prefixo}-vendedor`}
            className={classeSelect}
            value={vendedor}
            onChange={(e) => onChange({ ...config, vendedor: e.target.value })}
          >
            <option value="">Escolha o vendedor…</option>
            {dados.vendedores.map((v) => (
              <option key={v.id} value={v.id}>
                {v.nome}
              </option>
            ))}
          </select>
        </Campo>
      )}
    </div>
  );
}

export function HumanoEditor(props: EditorProps) {
  return (
    <div className="space-y-4">
      <DestinoHumano {...props} prefixo="humano" />
      <Aviso>A pessoa recebe a conversa com o resumo pronto, sem precisar reler tudo.</Aviso>
    </div>
  );
}
