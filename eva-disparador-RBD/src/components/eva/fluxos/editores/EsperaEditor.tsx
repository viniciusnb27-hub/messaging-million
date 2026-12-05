import { Input } from "@/components/ui/input";
import { Aviso, Campo, classeSelect } from "./campo";
import type { EditorProps } from "./tipos";

export function EsperaEditor({ config, onChange, erros, binding }: EditorProps) {
  const usaDias =
    binding?.kind === "regua_dias"
      ? true
      : binding?.kind === "followup_passo"
        ? false
        : config.dias !== undefined && config.horas === undefined;
  const unidade = usaDias ? "dias" : "horas";
  const valor = config[unidade];
  const travado = Boolean(binding);

  const setValor = (v: string) => onChange({ ...config, [unidade]: v === "" ? "" : Number(v) });
  const setUnidade = (u: string) => {
    const atual = config[unidade];
    onChange({
      ...config,
      horas: u === "horas" ? atual : undefined,
      dias: u === "dias" ? atual : undefined,
    });
  };

  return (
    <div className="space-y-4">
      <div className="grid grid-cols-[1fr_auto] gap-3">
        <Campo id="espera-valor" rotulo="Esperar" erro={erros.horas ?? erros.dias}>
          <Input
            id="espera-valor"
            type="number"
            min={binding?.kind === "regua_dias" && binding.campo === "warn_days_before" ? 0 : 1}
            value={String(valor ?? "")}
            onChange={(e) => setValor(e.target.value)}
          />
        </Campo>
        <Campo id="espera-unidade" rotulo="Unidade">
          <select
            id="espera-unidade"
            className={classeSelect}
            value={unidade}
            disabled={travado}
            onChange={(e) => setUnidade(e.target.value)}
          >
            <option value="horas">horas</option>
            <option value="dias">dias</option>
          </select>
        </Campo>
      </div>
      {binding?.kind === "followup_passo" ? (
        <Aviso>
          Este tempo é o do follow-up de verdade: ao salvar, muda o intervalo para todos os
          clientes. Mínimo de 1 hora.
        </Aviso>
      ) : null}
      {binding?.kind === "regua_dias" ? (
        <Aviso>
          {binding.campo === "suspend_after_days"
            ? "Dias depois do vencimento até suspender. Ao salvar, vale para toda a régua de cobrança."
            : "Dias antes da suspensão em que o cliente recebe o último aviso. Ao salvar, vale para toda a régua."}
        </Aviso>
      ) : null}
    </div>
  );
}
