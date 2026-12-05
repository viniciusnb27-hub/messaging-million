import { useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { GlassCard } from "@/components/eva";
import { salvarConfiguracao } from "@/lib/eva/campaigns/message-library-client";
import {
  CONFIG_PADRAO_BIBLIOTECA,
  type Arvore,
  type ConfigRow,
} from "@/lib/eva/campaigns/message-library";
import { useAcao } from "./uso-biblioteca";

type Campos = {
  aprendizadoAtivo: boolean;
  tetoPct: string;
  amostraMinima: string;
  limiarSairPct: string;
  limiarBloqueioPct: string;
};

function paraCampos(config: ConfigRow): Campos {
  return {
    aprendizadoAtivo: config.aprendizadoAtivo,
    tetoPct: String(Math.round(config.tetoPct * 1000) / 10),
    amostraMinima: String(config.amostraMinima),
    limiarSairPct: String(config.limiarSairPct),
    limiarBloqueioPct: String(config.limiarBloqueioPct),
  };
}

function lerNumero(valor: string): number {
  return Number(valor.replace(",", "."));
}

function Campo({
  id,
  rotulo,
  ajuda,
  valor,
  desabilitado,
  onChange,
}: {
  id: string;
  rotulo: string;
  ajuda: string;
  valor: string;
  desabilitado: boolean;
  onChange: (valor: string) => void;
}) {
  return (
    <div className="space-y-1.5">
      <Label htmlFor={id}>{rotulo}</Label>
      <Input
        id={id}
        inputMode="decimal"
        value={valor}
        disabled={desabilitado}
        className="max-w-40"
        onChange={(evento) => onChange(evento.target.value)}
        aria-describedby={`${id}-ajuda`}
      />
      <p id={`${id}-ajuda`} className="text-xs text-muted-foreground">
        {ajuda}
      </p>
    </div>
  );
}

/** Liga ou desliga o aprendizado automático e ajusta os limites, em palavras simples. */
export function AprendizadoPainel({ arvore, empresaId }: { arvore: Arvore; empresaId: string }) {
  const { ocupado, executar } = useAcao(empresaId);
  const podeEditar = arvore.podeEditar;
  const [campos, setCampos] = useState<Campos>(() =>
    paraCampos(arvore.config ?? CONFIG_PADRAO_BIBLIOTECA),
  );
  const [erro, setErro] = useState<string | null>(null);

  const mudar = <K extends keyof Campos>(chave: K, valor: Campos[K]) =>
    setCampos((atual) => ({ ...atual, [chave]: valor }));

  const salvar = async () => {
    const teto = lerNumero(campos.tetoPct) / 100;
    const amostra = Math.round(lerNumero(campos.amostraMinima));
    const sair = lerNumero(campos.limiarSairPct);
    const bloqueio = lerNumero(campos.limiarBloqueioPct);
    if (!(teto > 0 && teto <= 0.5)) {
      setErro("O limite de uso por versão precisa ficar entre 0,1% e 50%.");
    } else if (!(amostra >= 20)) {
      setErro("A amostra mínima precisa ser de pelo menos 20 envios.");
    } else if (!(sair > 0 && sair <= 50) || !(bloqueio > 0 && bloqueio <= 50)) {
      setErro("Os limites de SAIR e de bloqueio precisam ficar entre 0,1% e 50%.");
    } else {
      setErro(null);
      await executar(
        () =>
          salvarConfiguracao(empresaId, {
            aprendizadoAtivo: campos.aprendizadoAtivo,
            tetoPct: teto,
            amostraMinima: amostra,
            limiarSairPct: sair,
            limiarBloqueioPct: bloqueio,
          }),
        "Configuração do aprendizado salva.",
      );
    }
  };

  return (
    <GlassCard className="space-y-5 p-4 sm:p-6">
      <div className="flex items-start justify-between gap-4">
        <div className="space-y-1">
          <Label htmlFor="mv-aprendizado" className="text-base font-semibold">
            Aprendizado automático
          </Label>
          <p className="max-w-xl text-sm text-muted-foreground">
            Quando ligado, a Eva usa mais as versões que mais geram resposta e pausa sozinha as que
            geram muitos pedidos de SAIR ou bloqueios.
          </p>
        </div>
        <Switch
          id="mv-aprendizado"
          checked={campos.aprendizadoAtivo}
          disabled={!podeEditar}
          onCheckedChange={(valor) => mudar("aprendizadoAtivo", valor)}
        />
      </div>
      <div className="grid gap-4 sm:grid-cols-2">
        <Campo
          id="mv-teto"
          rotulo="Uso máximo de uma versão no dia (%)"
          ajuda="Nenhuma versão passa dessa parte dos envios do dia. Evita repetir demais a mesma frase."
          valor={campos.tetoPct}
          desabilitado={!podeEditar}
          onChange={(valor) => mudar("tetoPct", valor)}
        />
        <Campo
          id="mv-amostra"
          rotulo="Envios mínimos para avaliar"
          ajuda="Antes disso, a versão ainda não conta como vencedora nem é pausada por resultado."
          valor={campos.amostraMinima}
          desabilitado={!podeEditar}
          onChange={(valor) => mudar("amostraMinima", valor)}
        />
        <Campo
          id="mv-sair"
          rotulo="Limite de pedidos de SAIR (%)"
          ajuda="Acima disso, a versão é pausada sozinha."
          valor={campos.limiarSairPct}
          desabilitado={!podeEditar}
          onChange={(valor) => mudar("limiarSairPct", valor)}
        />
        <Campo
          id="mv-bloqueio"
          rotulo="Limite de bloqueios (%)"
          ajuda="Acima disso, a versão é pausada sozinha."
          valor={campos.limiarBloqueioPct}
          desabilitado={!podeEditar}
          onChange={(valor) => mudar("limiarBloqueioPct", valor)}
        />
      </div>
      {erro ? (
        <p className="eva-tone-danger rounded-lg border p-3 text-sm" role="alert">
          {erro}
        </p>
      ) : null}
      {podeEditar ? (
        <Button className="min-h-11 sm:min-h-9" disabled={ocupado} onClick={() => void salvar()}>
          {ocupado ? "Salvando…" : "Salvar configuração"}
        </Button>
      ) : null}
    </GlassCard>
  );
}
