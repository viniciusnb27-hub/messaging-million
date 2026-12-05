import { useState, type ReactNode } from "react";
import { CircleAlert, CircleCheck, CircleSlash } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Switch } from "@/components/ui/switch";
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

/** Um único estado por integração: desligada, ligada mas faltando algo, ou funcionando. */
export type IntegrationState = "off" | "needs_setup" | "working" | "error";

const STATE_VIEW: Record<
  IntegrationState,
  { label: string; tone: "neutral" | "warning" | "success" | "danger"; icon: ReactNode }
> = {
  off: {
    label: "Desligada",
    tone: "neutral",
    icon: <CircleSlash className="size-3.5" aria-hidden="true" />,
  },
  needs_setup: {
    label: "Ligada, falta configurar",
    tone: "warning",
    icon: <CircleAlert className="size-3.5" aria-hidden="true" />,
  },
  working: {
    label: "Funcionando",
    tone: "success",
    icon: <CircleCheck className="size-3.5" aria-hidden="true" />,
  },
  error: {
    label: "Com erro",
    tone: "danger",
    icon: <CircleAlert className="size-3.5" aria-hidden="true" />,
  },
};

export type IntegrationStateBarProps = {
  title: string;
  description?: string;
  state: IntegrationState;
  /** Frase que diz o que falta (ou o que deu errado). */
  detail?: string | null;
  /** Botão que resolve o que falta. */
  action?: { label: string; onClick: () => void } | null;
  /** Última atividade, já formatada. */
  lastActivity?: string | null;
  /** `null` esconde o interruptor (ainda carregando, sem empresa ou sem permissão). */
  enabled: boolean | null;
  switchBusy?: boolean;
  onToggle: (next: boolean) => void;
  /** Nome para o leitor de tela: "Pedidos Open Delivery nesta empresa". */
  switchName: string;
  turnOffTitle: string;
  turnOffDescription: string;
};

/**
 * Cabeçalho de uma integração: título, UM selo de estado, o que falta com botão,
 * e o interruptor sempre coerente com o selo. Desligar pede confirmação.
 */
export function IntegrationStateBar(props: IntegrationStateBarProps) {
  const view = STATE_VIEW[props.state];
  const [confirmOff, setConfirmOff] = useState(false);
  const enabled = props.enabled;
  return (
    <GlassCard className="space-y-3 p-4" data-testid="integration-state-bar">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="text-base font-semibold">{props.title}</h2>
          {props.description ? (
            <p className="mt-1 text-xs text-muted-foreground">{props.description}</p>
          ) : null}
        </div>
        <div className="flex min-h-11 items-center gap-3">
          <StatusBadge tone={view.tone} icon={view.icon}>
            {view.label}
          </StatusBadge>
          {enabled === null ? null : (
            <label className="flex min-h-11 items-center gap-2 text-sm">
              <Switch
                checked={enabled}
                disabled={props.switchBusy}
                aria-label={`${enabled ? "Desligar" : "Ligar"} ${props.switchName}`}
                className="data-[state=unchecked]:border-border data-[state=unchecked]:bg-muted"
                onCheckedChange={(next) => (next ? props.onToggle(true) : setConfirmOff(true))}
              />
              <span className="text-muted-foreground">{enabled ? "Ligada" : "Desligada"}</span>
            </label>
          )}
        </div>
      </div>
      {props.detail || props.lastActivity ? (
        <div className="flex flex-wrap items-center gap-x-4 gap-y-2 text-sm">
          {props.detail ? <p className="text-foreground">{props.detail}</p> : null}
          {props.action ? (
            <Button variant="outline" className="min-h-11" onClick={props.action.onClick}>
              {props.action.label}
            </Button>
          ) : null}
          {props.lastActivity ? (
            <p className="text-muted-foreground">Última atividade: {props.lastActivity}</p>
          ) : null}
        </div>
      ) : null}
      <AlertDialog open={confirmOff} onOpenChange={setConfirmOff}>
        <AlertDialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <AlertDialogHeader>
            <AlertDialogTitle>{props.turnOffTitle}</AlertDialogTitle>
            <AlertDialogDescription>{props.turnOffDescription}</AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter className="gap-2">
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction
              className="bg-destructive text-destructive-foreground hover:bg-destructive/90"
              onClick={() => props.onToggle(false)}
            >
              Desligar
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </GlassCard>
  );
}
