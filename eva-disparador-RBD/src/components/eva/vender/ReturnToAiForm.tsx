import { useState } from "react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";

export type ReturnToAiValues = { summary: string; outcome: string; nextAction: string };

export type ReturnToAiFormProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  /** Devolve `true` quando a devolução funcionou (o formulário fecha e limpa). */
  onSubmit: (values: ReturnToAiValues) => Promise<boolean>;
  busy?: boolean;
};

const EMPTY: ReturnToAiValues = { summary: "", outcome: "", nextAction: "" };

// eslint-disable-next-line react-refresh/only-export-components
export function validateReturnToAi(values: ReturnToAiValues) {
  const errors: Partial<Record<keyof ReturnToAiValues, string>> = {};
  if (!values.summary.trim()) errors.summary = "Conte em uma frase o que aconteceu.";
  if (!values.outcome.trim()) errors.outcome = "Diga o resultado: vendeu, não quis, vai pensar...";
  if (!values.nextAction.trim()) errors.nextAction = "Diga o que a Eva deve fazer a seguir.";
  return errors;
}

/** Os três campos que a Eva exige para reassumir a conversa (no lugar dos `window.prompt`). */
export function ReturnToAiForm({
  open,
  onOpenChange,
  onSubmit,
  busy = false,
}: ReturnToAiFormProps) {
  const [values, setValues] = useState<ReturnToAiValues>(EMPTY);
  const [touched, setTouched] = useState(false);
  const errors = validateReturnToAi(values);

  const set = (field: keyof ReturnToAiValues) => (value: string) =>
    setValues((current) => ({ ...current, [field]: value }));

  const submit = async () => {
    setTouched(true);
    if (Object.keys(errors).length > 0) return;
    const ok = await onSubmit({
      summary: values.summary.trim(),
      outcome: values.outcome.trim(),
      nextAction: values.nextAction.trim(),
    });
    if (ok) {
      setValues(EMPTY);
      setTouched(false);
      onOpenChange(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>Devolver à Eva</DialogTitle>
          <DialogDescription>
            A Eva retoma a conversa com o cliente. Preencha os três campos para ela saber de onde
            continuar.
          </DialogDescription>
        </DialogHeader>
        <form
          className="space-y-4"
          onSubmit={(event) => {
            event.preventDefault();
            void submit();
          }}
          noValidate
        >
          <div className="space-y-1.5">
            <Label htmlFor="return-summary">Resumo do atendimento</Label>
            <Textarea
              id="return-summary"
              value={values.summary}
              onChange={(event) => set("summary")(event.target.value)}
              aria-invalid={touched && Boolean(errors.summary)}
              aria-describedby={touched && errors.summary ? "return-summary-error" : undefined}
              rows={3}
              className="border-eva-v-border bg-eva-v-surface-sunken"
              disabled={busy}
            />
            {touched && errors.summary ? (
              <p id="return-summary-error" className="text-xs text-destructive" role="alert">
                {errors.summary}
              </p>
            ) : null}
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="return-outcome">Resultado</Label>
            <Input
              id="return-outcome"
              value={values.outcome}
              onChange={(event) => set("outcome")(event.target.value)}
              aria-invalid={touched && Boolean(errors.outcome)}
              aria-describedby={touched && errors.outcome ? "return-outcome-error" : undefined}
              className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
              disabled={busy}
            />
            {touched && errors.outcome ? (
              <p id="return-outcome-error" className="text-xs text-destructive" role="alert">
                {errors.outcome}
              </p>
            ) : null}
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="return-next">Próxima ação da Eva</Label>
            <Input
              id="return-next"
              value={values.nextAction}
              onChange={(event) => set("nextAction")(event.target.value)}
              aria-invalid={touched && Boolean(errors.nextAction)}
              aria-describedby={touched && errors.nextAction ? "return-next-error" : undefined}
              className="min-h-11 border-eva-v-border bg-eva-v-surface-sunken"
              disabled={busy}
            />
            {touched && errors.nextAction ? (
              <p id="return-next-error" className="text-xs text-destructive" role="alert">
                {errors.nextAction}
              </p>
            ) : null}
          </div>
          <DialogFooter className="gap-2 sm:gap-0">
            <Button
              type="button"
              variant="outline"
              className="min-h-11 sm:min-h-9"
              onClick={() => onOpenChange(false)}
              disabled={busy}
            >
              Cancelar
            </Button>
            <Button type="submit" className="min-h-11 sm:min-h-9" disabled={busy}>
              {busy ? "Devolvendo…" : "Devolver à Eva"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
