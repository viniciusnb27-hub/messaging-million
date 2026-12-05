import { Input } from "@/components/ui/input";
import { Aviso, Campo } from "./campo";
import type { EditorProps } from "./tipos";

/** Lê a próxima resposta do cliente. As saídas (interesse, objeção, preço, humano, SAIR, outro, sem resposta) vêm do desenho. */
export function IntencaoEditor({ config, onChange, erros }: EditorProps) {
  return (
    <div className="space-y-4">
      <Campo
        id="intencao-horas"
        rotulo="Esperar a resposta por (horas)"
        erro={erros.aguardar_horas}
      >
        <Input
          id="intencao-horas"
          type="number"
          min={1}
          max={168}
          value={String(config.aguardar_horas ?? 24)}
          onChange={(e) =>
            onChange({
              ...config,
              aguardar_horas: e.target.value === "" ? "" : Number(e.target.value),
            })
          }
        />
      </Campo>
      <Aviso>
        A Eva lê a resposta por regra primeiro (SAIR e casos claros, sem custo) e só usa IA quando
        precisa. Sem resposta no prazo, o fluxo segue pela saída &quot;sem resposta&quot;.
      </Aviso>
    </div>
  );
}
