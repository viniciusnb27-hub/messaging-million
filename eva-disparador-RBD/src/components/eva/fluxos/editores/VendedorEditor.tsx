import { Input } from "@/components/ui/input";
import {
  CRITERIOS_VENDEDOR_BOOLEANOS,
  CRITERIOS_VENDEDOR_NUMERICOS,
} from "@/lib/eva/fluxos/tipos-no";
import { Aviso, Campo, classeSelect } from "./campo";
import { DestinoHumano } from "./HumanoEditor";
import type { EditorProps } from "./tipos";

export function VendedorEditor(props: EditorProps) {
  const { config, onChange, erros } = props;
  const criterios = (config.criterios ?? {}) as Record<string, unknown>;
  const setCrit = (patch: Record<string, unknown>) =>
    onChange({ ...config, criterios: { ...criterios, ...patch } });

  return (
    <div className="space-y-5">
      <Aviso tom="alerta">O vendedor só pré-monta a proposta. O cliente paga no portal.</Aviso>

      <fieldset className="space-y-2.5">
        <legend className="mb-1 text-sm font-medium">Quando o contato vem para o vendedor</legend>
        <p className="text-xs text-muted-foreground">
          A Eva vende sozinha. Ligue ou desligue cada situação e ajuste os números.
        </p>
        {CRITERIOS_VENDEDOR_BOOLEANOS.map((c) => (
          <label key={c.chave} className="flex cursor-pointer items-center gap-2 text-sm">
            <input
              type="checkbox"
              checked={criterios[c.chave] === true}
              onChange={(e) => setCrit({ [c.chave]: e.target.checked })}
            />
            {c.rotulo}
          </label>
        ))}
        {CRITERIOS_VENDEDOR_NUMERICOS.map((c) => {
          const ligado = criterios[c.chave] !== undefined && criterios[c.chave] !== null;
          return (
            <div key={c.chave} className="space-y-1">
              <div className="flex flex-wrap items-center gap-2 text-sm">
                <label className="flex cursor-pointer items-center gap-2">
                  <input
                    type="checkbox"
                    checked={ligado}
                    aria-label={`Ligar: ${c.antes} ${c.depois}`}
                    onChange={(e) =>
                      setCrit({ [c.chave]: e.target.checked ? c.padrao : undefined })
                    }
                  />
                  {c.antes}
                </label>
                <Input
                  aria-label={c.rotulo}
                  type="number"
                  min={c.min}
                  max={c.max}
                  className="h-8 w-20"
                  disabled={!ligado}
                  value={ligado ? String(criterios[c.chave]) : ""}
                  onChange={(e) =>
                    setCrit({ [c.chave]: e.target.value === "" ? "" : Number(e.target.value) })
                  }
                />
                <span>{c.depois}</span>
              </div>
              {erros[c.chave] ? (
                <p role="alert" className="text-xs text-destructive">
                  {erros[c.chave]}
                </p>
              ) : null}
            </div>
          );
        })}
        {erros.criterios ? (
          <p role="alert" className="text-xs text-destructive">
            {erros.criterios}
          </p>
        ) : null}
      </fieldset>

      <DestinoHumano {...props} prefixo="vendedor" />

      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
        <Campo
          id="vendedor-sla"
          rotulo="Prazo do vendedor (horas úteis)"
          erro={erros.sla_horas}
          ajuda="Conta só das 8h às 20h. Fora do horário, a Eva segue atendendo e o vendedor assume às 8h."
        >
          <Input
            id="vendedor-sla"
            type="number"
            min={1}
            max={168}
            value={String(config.sla_horas ?? "")}
            onChange={(e) =>
              onChange({
                ...config,
                sla_horas: e.target.value === "" ? "" : Number(e.target.value),
              })
            }
          />
        </Campo>
        <Campo id="vendedor-sla-acao" rotulo="Se o prazo estourar" erro={erros.sla_acao}>
          <select
            id="vendedor-sla-acao"
            className={classeSelect}
            value={String(config.sla_acao ?? "")}
            onChange={(e) => onChange({ ...config, sla_acao: e.target.value })}
          >
            <option value="">Escolha…</option>
            <option value="volta_eva">
              Volta para a Eva, que segue vendendo (Diretoria é avisada)
            </option>
            <option value="diretoria">Sobe para a Diretoria</option>
          </select>
        </Campo>
      </div>
    </div>
  );
}
