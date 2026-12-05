import { useState } from "react";
import { Sparkles } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { GlassCard } from "@/components/eva";
import {
  INSTRUCTION_MAX,
  canAskRewrite,
  powerButtonLabel,
  powerConfirmText,
  powerErrorText,
  powerLastLabel,
  requestPromptRewrite,
  setAgentPower,
  type PowerLast,
} from "@/lib/eva/agents-natural";

/** Botão Ligar/Desligar da Diretoria, com confirmação e a última troca (quem e quando). */
export function AgentPowerButton({
  empresaId,
  agentId,
  type,
  on,
  last,
  onChanged,
}: {
  empresaId: string;
  agentId: string;
  type: string;
  on: boolean;
  last: PowerLast | undefined;
  onChanged: (nextOn: boolean) => void;
}) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const target = !on;
  const text = powerConfirmText(type, target);
  const lastText = powerLastLabel(last);

  const confirm = async () => {
    setBusy(true);
    try {
      await setAgentPower(empresaId, agentId, target);
      toast.success(target ? "Agente ligado" : "Agente desligado");
      setOpen(false);
      onChanged(target);
    } catch (e) {
      toast.error(powerErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="flex flex-col items-start gap-1 sm:items-end">
      <Button
        variant={on ? "outline" : "default"}
        onClick={() => setOpen(true)}
        data-testid="agent-power-button"
      >
        {powerButtonLabel(on)}
      </Button>
      {type === "prospecting" ? (
        <p className="max-w-xs text-xs text-muted-foreground sm:text-right">
          {on
            ? "Desligar não muda a Fila de disparos."
            : "Ligar não fura a Fila de disparos: ela continua pausada até a Diretoria liberar."}
        </p>
      ) : null}
      {lastText ? <p className="text-xs text-muted-foreground">{lastText}</p> : null}
      <AlertDialog open={open} onOpenChange={setOpen}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>{text.title}</AlertDialogTitle>
            <AlertDialogDescription>{text.body}</AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel disabled={busy}>Voltar</AlertDialogCancel>
            <AlertDialogAction
              disabled={busy}
              onClick={(event) => {
                event.preventDefault();
                void confirm();
              }}
            >
              {busy ? "Aguarde…" : `Sim, ${powerButtonLabel(on).toLowerCase()}`}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}

/**
 * "Diga o que quer mudar": a EVA propõe um texto novo e mostra ANTES x DEPOIS. Nada é salvo aqui:
 * "Usar este texto" só preenche o editor; o texto só vale quando o dono clica em Salvar.
 */
export function PromptAssistant({
  empresaId,
  agentId,
  currentPrompt,
  onUse,
}: {
  empresaId: string;
  agentId: string;
  currentPrompt: string;
  onUse: (next: string) => void;
}) {
  const [instruction, setInstruction] = useState("");
  const [busy, setBusy] = useState(false);
  const [proposal, setProposal] = useState<{ before: string; after: string } | null>(null);

  const ask = async () => {
    setBusy(true);
    try {
      const after = await requestPromptRewrite({
        empresaId,
        agentId,
        instruction,
        currentPrompt,
      });
      setProposal({ before: currentPrompt, after });
    } catch (e) {
      toast.error(e instanceof Error ? e.message : "Não foi possível pedir a mudança.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <div
      className="space-y-3 rounded-2xl border border-border/60 p-4"
      data-testid="prompt-assistant"
    >
      <div className="space-y-2">
        <Label htmlFor="agent-instruction" className="flex items-center gap-2">
          <Sparkles className="size-4 text-primary" /> Diga o que quer mudar
        </Label>
        <Textarea
          id="agent-instruction"
          rows={3}
          maxLength={INSTRUCTION_MAX}
          value={instruction}
          onChange={(e) => setInstruction(e.target.value)}
          placeholder="Ex.: fale mais curto e ofereça a consulta grátis antes do preço"
        />
        <p className="text-xs text-muted-foreground">
          A EVA reescreve o texto e mostra antes e depois. Nada muda até você usar o texto e clicar
          em Salvar.
        </p>
      </div>
      <Button
        variant="outline"
        onClick={() => void ask()}
        disabled={!canAskRewrite(instruction, busy) || !currentPrompt.trim()}
      >
        {busy ? "Pensando…" : "Sugerir novo texto"}
      </Button>
      {proposal ? (
        <div className="space-y-3" data-testid="prompt-before-after">
          <div className="grid gap-3 md:grid-cols-2">
            <GlassCard className="space-y-2 p-3">
              <p className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                Antes
              </p>
              <p className="max-h-72 overflow-auto whitespace-pre-wrap text-sm">
                {proposal.before}
              </p>
            </GlassCard>
            <GlassCard className="space-y-2 border-primary/40 p-3">
              <p className="text-xs font-semibold uppercase tracking-wide text-primary">Depois</p>
              <p className="max-h-72 overflow-auto whitespace-pre-wrap text-sm">{proposal.after}</p>
            </GlassCard>
          </div>
          <div className="flex flex-wrap gap-2">
            <Button
              onClick={() => {
                onUse(proposal.after);
                setProposal(null);
                setInstruction("");
                toast.success("Texto novo no editor. Clique em Salvar para valer.");
              }}
            >
              Usar este texto
            </Button>
            <Button variant="ghost" onClick={() => setProposal(null)}>
              Descartar
            </Button>
          </div>
        </div>
      ) : null}
    </div>
  );
}
