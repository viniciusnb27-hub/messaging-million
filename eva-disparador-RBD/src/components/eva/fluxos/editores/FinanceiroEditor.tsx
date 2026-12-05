import { ACOES_FINANCEIRO } from "@/lib/eva/fluxos/tipos-no";
import { Aviso } from "./campo";
import type { EditorProps } from "./tipos";

export function FinanceiroEditor({ config, onChange, erros }: EditorProps) {
  const escolhida = String(config.acao ?? "");
  return (
    <div className="space-y-4">
      <div role="radiogroup" aria-label="Ação financeira" className="space-y-2">
        {ACOES_FINANCEIRO.map((a) => (
          <label
            key={a.valor}
            className={`flex cursor-pointer items-start gap-3 rounded-md border px-3 py-2.5 text-sm hover:bg-muted/50 ${
              escolhida === a.valor ? "border-primary bg-primary/5" : ""
            }`}
          >
            <input
              type="radio"
              name="acao-financeira"
              className="mt-1"
              value={a.valor}
              checked={escolhida === a.valor}
              onChange={() => onChange({ ...config, acao: a.valor })}
            />
            <span>
              <span className="block font-medium">{a.rotulo}</span>
              <span className="block text-xs text-muted-foreground">{a.ajuda}</span>
            </span>
          </label>
        ))}
      </div>
      {erros.acao ? (
        <p role="alert" className="text-xs text-destructive">
          {erros.acao}
        </p>
      ) : null}
      <Aviso>
        A ação usa o Financeiro que já existe. Cortesia, degustação, dependente e cancelado nunca
        são cobrados.
      </Aviso>
    </div>
  );
}
