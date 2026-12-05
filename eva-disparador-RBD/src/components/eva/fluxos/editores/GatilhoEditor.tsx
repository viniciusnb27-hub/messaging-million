import { Input } from "@/components/ui/input";
import { Badge } from "@/components/ui/badge";
import { EVENTOS_GATILHO, EVENTO_COM_NUMERO, PORTAS_DE_ENTRADA } from "@/lib/eva/fluxos/tipos-no";
import { Aviso, Campo, classeSelect } from "./campo";
import type { EditorProps, OpcaoSimples } from "./tipos";

const FILTROS: Array<{
  chave: string;
  rotulo: string;
  fonte?: "produtos" | "campanhas" | "chips";
}> = [
  { chave: "produto", rotulo: "Produto", fonte: "produtos" },
  { chave: "campanha", rotulo: "Campanha", fonte: "campanhas" },
  { chave: "chip", rotulo: "Chip", fonte: "chips" },
  { chave: "utm_source", rotulo: "UTM de origem" },
  { chave: "utm_campaign", rotulo: "UTM de campanha" },
];

export function GatilhoEditor({ config, onChange, erros, dados }: EditorProps) {
  const evento = String(config.event ?? "");
  const porta = PORTAS_DE_ENTRADA.find((p) => p.valor === evento);
  const params = (config.params ?? {}) as Record<string, unknown>;
  const extra = EVENTO_COM_NUMERO[evento];
  const setParams = (p: Record<string, unknown>) => {
    const limpo = Object.fromEntries(
      Object.entries(p).filter(([, v]) => v !== "" && v !== undefined),
    );
    onChange({ ...config, params: limpo });
  };

  return (
    <div className="space-y-4">
      <Campo id="gatilho-evento" rotulo="Quando este fluxo começa" erro={erros.event}>
        <select
          id="gatilho-evento"
          className={classeSelect}
          value={evento}
          onChange={(e) => onChange({ ...config, event: e.target.value, params: {} })}
        >
          <option value="">Escolha…</option>
          <optgroup label="Acontecimentos">
            {EVENTOS_GATILHO.map((ev) => (
              <option key={ev.valor} value={ev.valor}>
                {ev.rotulo}
              </option>
            ))}
          </optgroup>
          <optgroup label="Portas de entrada do contato">
            {PORTAS_DE_ENTRADA.map((p) => (
              <option key={p.valor} value={p.valor}>
                {p.rotulo}
                {p.pronta ? "" : " (em preparação)"}
              </option>
            ))}
          </optgroup>
        </select>
      </Campo>

      {porta && !porta.pronta ? (
        <Aviso tom="alerta">
          <Badge variant="outline" className="mr-2">
            Em preparação
          </Badge>
          Esta porta ainda não tem integração. Você pode deixar o desenho pronto, mas nenhum contato
          entra por aqui até a integração ser ligada.
        </Aviso>
      ) : null}

      {extra ? (
        <Campo id="gatilho-numero" rotulo={extra.rotulo} erro={erros.params}>
          <Input
            id="gatilho-numero"
            type="number"
            min={1}
            value={String(params[extra.campo] ?? "")}
            onChange={(e) =>
              setParams({
                ...params,
                [extra.campo]: e.target.value === "" ? "" : Number(e.target.value),
              })
            }
          />
        </Campo>
      ) : null}

      {porta ? (
        <fieldset className="space-y-3 rounded-md border p-3">
          <legend className="px-1 text-xs font-medium text-muted-foreground">
            Filtros (opcionais)
          </legend>
          {FILTROS.map((f) => {
            const opcoes: OpcaoSimples[] = f.fonte ? dados[f.fonte] : [];
            const id = `gatilho-filtro-${f.chave}`;
            return (
              <Campo key={f.chave} id={id} rotulo={f.rotulo}>
                {f.fonte && opcoes.length ? (
                  <select
                    id={id}
                    className={classeSelect}
                    value={String(params[f.chave] ?? "")}
                    onChange={(e) => setParams({ ...params, [f.chave]: e.target.value })}
                  >
                    <option value="">Todos</option>
                    {opcoes.map((o) => (
                      <option key={o.id} value={o.id}>
                        {o.nome}
                      </option>
                    ))}
                  </select>
                ) : (
                  <Input
                    id={id}
                    placeholder="Todos"
                    value={String(params[f.chave] ?? "")}
                    onChange={(e) => setParams({ ...params, [f.chave]: e.target.value })}
                  />
                )}
              </Campo>
            );
          })}
        </fieldset>
      ) : null}
    </div>
  );
}
