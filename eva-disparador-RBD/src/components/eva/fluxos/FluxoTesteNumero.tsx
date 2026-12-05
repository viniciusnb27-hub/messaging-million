import { useRef, useState } from "react";
import { Loader2, Smartphone } from "lucide-react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  chamarTesteNaEdge,
  executarTeste,
  numeroValido,
  type AndamentoDoTeste,
  type ChamadaDoTeste,
} from "@/lib/eva/fluxos/teste-numero";
import type { FluxoGraph } from "@/lib/eva/fluxos/types";

/** Motivo mostrado quando o botão "Testar no meu WhatsApp" está desligado. */
export const MOTIVO_SEM_DESTINO =
  "Cadastre um número na lista de destinos de teste da empresa para liberar este teste.";

/**
 * Roda o Flow em modo teste: lead fictício, só para o número que esteja na lista de destinos de
 * teste, esperas encurtadas (1 dia vira 1 minuto, no máximo 10 minutos no total). Não mexe em lead
 * real, etapa, cobrança nem métrica.
 */
export function FluxoTesteNumero({
  open,
  onOpenChange,
  empresaId,
  flowId,
  graph,
  chamar = chamarTesteNaEdge,
  esperar = (s) => new Promise((resolve) => setTimeout(resolve, s * 1000)),
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  empresaId: string;
  flowId: string;
  graph: FluxoGraph;
  chamar?: ChamadaDoTeste;
  esperar?: (segundos: number) => Promise<void>;
}) {
  const [numero, setNumero] = useState("");
  const [rodando, setRodando] = useState(false);
  const [andamento, setAndamento] = useState<AndamentoDoTeste | null>(null);
  const [erro, setErro] = useState<string | null>(null);
  const [concluido, setConcluido] = useState(false);
  const cancelar = useRef(false);

  const iniciar = async () => {
    cancelar.current = false;
    setRodando(true);
    setErro(null);
    setConcluido(false);
    setAndamento(null);
    try {
      const final = await executarTeste({
        chamar,
        base: {
          empresaId,
          flowId,
          destination: numero.replace(/\D/g, ""),
          testId: crypto.randomUUID(),
          graph,
        },
        esperar,
        cancelado: () => cancelar.current,
        aoAndar: setAndamento,
      });
      setConcluido(!cancelar.current && final.plano.steps.length > 0);
      if (final.plano.steps.length === 0)
        setErro("Este Flow não tem mensagem de WhatsApp para testar.");
    } catch (e) {
      setErro(e instanceof Error ? e.message : "Não foi possível rodar o teste agora.");
    } finally {
      setRodando(false);
    }
  };

  const fechar = (aberto: boolean) => {
    if (!aberto) cancelar.current = true;
    onOpenChange(aberto);
  };

  return (
    <Dialog open={open} onOpenChange={fechar}>
      <DialogContent className="sm:max-w-lg" data-testid="fluxo-teste-numero">
        <DialogHeader>
          <DialogTitle>Testar no meu WhatsApp</DialogTitle>
          <DialogDescription>
            Roda o Flow com um cliente fictício e manda as mensagens só para o seu número de teste.
            As esperas encurtam (1 dia vira 1 minuto, no máximo 10 minutos). Não mexe em cliente
            real, etapa, cobrança nem números.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-1.5">
          <Label htmlFor="flow-teste-numero">Seu número de teste (com DDD)</Label>
          <Input
            id="flow-teste-numero"
            inputMode="tel"
            value={numero}
            placeholder="Ex.: 41 99999-0001"
            disabled={rodando}
            onChange={(event) => setNumero(event.target.value)}
          />
          <p className="text-xs text-muted-foreground">
            Só vale para número que já está na lista de destinos de teste da empresa. O número não é
            guardado.
          </p>
        </div>
        {erro ? (
          <p role="alert" data-testid="fluxo-teste-erro" className="text-sm text-destructive">
            {erro}
          </p>
        ) : null}
        {andamento ? (
          <ol data-testid="fluxo-teste-passos" className="space-y-1 text-xs">
            {andamento.plano.steps.map((p) => {
              const enviado = andamento.enviados.includes(p.nodeId);
              return (
                <li key={p.nodeId} data-enviado={enviado ? "true" : "false"}>
                  {enviado ? "Enviada" : p.nodeId === andamento.proximo ? "Próxima" : "Na fila"}:{" "}
                  <span className="font-semibold">{p.label}</span>{" "}
                  <span className="text-muted-foreground">(em {p.delaySeconds}s)</span>
                </li>
              );
            })}
          </ol>
        ) : null}
        {concluido ? (
          <p data-testid="fluxo-teste-concluido" className="text-sm text-success">
            Teste concluído. Confira as mensagens no seu WhatsApp.
          </p>
        ) : null}
        <DialogFooter className="gap-2">
          <Button
            variant="ghost"
            onClick={() => (rodando ? (cancelar.current = true) : fechar(false))}
          >
            {rodando ? "Parar o teste" : "Fechar"}
          </Button>
          <Button
            data-testid="fluxo-teste-iniciar"
            onClick={() => void iniciar()}
            disabled={rodando || !numeroValido(numero)}
          >
            {rodando ? (
              <Loader2 className="size-4 animate-spin" />
            ) : (
              <Smartphone className="size-4" />
            )}{" "}
            Enviar teste
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
