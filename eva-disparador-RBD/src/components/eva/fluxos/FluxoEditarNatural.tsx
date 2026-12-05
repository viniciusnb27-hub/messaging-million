import { useState } from "react";
import { Loader2, Wand2 } from "lucide-react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { getNodeCatalog, resumoDoNo } from "@/lib/eva/fluxos/node-catalog";
import {
  PEDIDO_MAX,
  conferirProposta,
  pedirMudancaNaEdge,
  podePedir,
  type PedirMudanca,
  type PropostaConferida,
} from "@/lib/eva/fluxos/editar-natural";
import type { FluxoGraph } from "@/lib/eva/fluxos/types";

/**
 * "Diga o que quer mudar": a IA propõe, a tela mostra antes e depois, e só o botão Aplicar leva a
 * proposta para o RASCUNHO aberto. Nunca salva sozinha e nunca publica.
 */
export function FluxoEditarNatural({
  open,
  onOpenChange,
  empresaId,
  flowId,
  graph,
  onAplicar,
  pedir = pedirMudancaNaEdge,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  empresaId: string;
  flowId: string;
  graph: FluxoGraph;
  /** Recebe o desenho novo; quem chama coloca no rascunho (com desfazer). */
  onAplicar: (graph: FluxoGraph) => void;
  pedir?: PedirMudanca;
}) {
  const [instrucao, setInstrucao] = useState("");
  const [ocupado, setOcupado] = useState(false);
  const [erro, setErro] = useState<string | null>(null);
  const [resultado, setResultado] = useState<PropostaConferida | null>(null);

  const fechar = (aberto: boolean) => {
    if (!aberto) {
      setResultado(null);
      setErro(null);
    }
    onOpenChange(aberto);
  };

  const propor = async () => {
    setOcupado(true);
    setErro(null);
    setResultado(null);
    try {
      const bruta = await pedir({ empresaId, flowId, instruction: instrucao, graph });
      setResultado(conferirProposta(graph, bruta));
    } catch (e) {
      setErro(e instanceof Error ? e.message : "Não foi possível pedir a mudança. Tente de novo.");
    } finally {
      setOcupado(false);
    }
  };

  const diff = resultado?.ok ? resultado.diff : null;
  const total = diff
    ? diff.nos_adicionados.length +
      diff.nos_removidos.length +
      diff.nos_alterados.length +
      diff.ligacoes_adicionadas.length +
      diff.ligacoes_removidas.length
    : 0;

  return (
    <Dialog open={open} onOpenChange={fechar}>
      <DialogContent
        className="max-h-[90vh] overflow-y-auto sm:max-w-xl"
        data-testid="fluxo-editar-natural"
      >
        <DialogHeader>
          <DialogTitle>Diga o que quer mudar</DialogTitle>
          <DialogDescription>
            A IA propõe a mudança e você vê o antes e o depois. Só entra no rascunho se você clicar
            em Aplicar. Nada é publicado.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-1.5">
          <Label htmlFor="flow-natural-pedido">O que mudar</Label>
          <Textarea
            id="flow-natural-pedido"
            value={instrucao}
            maxLength={PEDIDO_MAX}
            rows={3}
            placeholder="Ex.: depois da primeira mensagem, espere 2 dias e mande um segundo lembrete"
            onChange={(event) => setInstrucao(event.target.value)}
          />
        </div>
        {erro ? (
          <p role="alert" data-testid="fluxo-natural-erro" className="text-sm text-destructive">
            {erro}
          </p>
        ) : null}
        {resultado && !resultado.ok ? (
          <div
            role="alert"
            data-testid="fluxo-natural-recusada"
            className="text-sm text-destructive"
          >
            <p className="font-semibold">A proposta foi recusada e não será aplicada:</p>
            <ul className="list-disc pl-5">
              {resultado.motivos.map((m) => (
                <li key={m}>{m}</li>
              ))}
            </ul>
          </div>
        ) : null}
        {diff ? (
          <section
            data-testid="fluxo-natural-diff"
            className="rounded-xl border border-primary/40 bg-primary/[0.04] p-3 text-xs leading-5"
          >
            <p className="font-semibold text-foreground">Antes e depois</p>
            {total === 0 ? (
              <p className="text-muted-foreground">A proposta não muda nada.</p>
            ) : null}
            {diff.nos_adicionados.map((n) => (
              <p key={`a-${n.id}`} className="text-success">
                + Caixa "{n.label}" ({getNodeCatalog(n.type).label}): {resumoDoNo(n)}
              </p>
            ))}
            {diff.nos_removidos.map((n) => (
              <p key={`r-${n.id}`} className="text-destructive">
                − Caixa "{n.label}"
              </p>
            ))}
            {diff.nos_alterados.map(({ antes, depois }) => (
              <p key={`m-${depois.id}`} className="text-foreground">
                ~ "{antes.label}": {resumoDoNo(antes)} → {resumoDoNo(depois)}
              </p>
            ))}
            {diff.ligacoes_adicionadas.length ? (
              <p className="text-success">+ {diff.ligacoes_adicionadas.length} seta(s) nova(s)</p>
            ) : null}
            {diff.ligacoes_removidas.length ? (
              <p className="text-destructive">
                − {diff.ligacoes_removidas.length} seta(s) removida(s)
              </p>
            ) : null}
          </section>
        ) : null}
        <DialogFooter className="gap-2">
          <Button variant="ghost" onClick={() => fechar(false)}>
            Fechar
          </Button>
          <Button
            variant="outline"
            onClick={() => void propor()}
            disabled={!podePedir(instrucao, ocupado)}
          >
            {ocupado ? <Loader2 className="size-4 animate-spin" /> : <Wand2 className="size-4" />}{" "}
            Propor mudança
          </Button>
          <Button
            data-testid="fluxo-natural-aplicar"
            disabled={!diff || total === 0}
            onClick={() => {
              if (resultado?.ok) {
                onAplicar(resultado.graph);
                fechar(false);
              }
            }}
          >
            Aplicar no rascunho
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
