import { useState, type FormEvent } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { usePatientAuth, type PatientSession } from "@/hooks/usePatientAuth";
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { patientLoginSafeError } from "@/lib/patient-login-errors";
import { isTrivialPatientPin, PATIENT_PIN_RULE_TEXT } from "@/lib/patient-pin-policy";

const pinDigits = (value: string) => value.replace(/\D/g, "").slice(0, 4);

/**
 * Creates or replaces the account PIN (/pin). The server accepts it only
 * within 10 minutes of a WhatsApp code verified on this browser: the login
 * code, or the sign-up code that created the account.
 */
export function PatientPinForm({
  onSaved,
  onCodeExpired,
  reset = false,
  heading = true,
}: {
  onSaved?: (session: PatientSession) => void;
  /** Shown as a button when the WhatsApp confirmation behind /pin has expired. */
  onCodeExpired?: () => void;
  reset?: boolean;
  /** The sign-up wizard names the step itself. */
  heading?: boolean;
}) {
  const auth = usePatientAuth();
  const [pin, setPin] = useState(""),
    [confirmation, setConfirmation] = useState(""),
    [error, setError] = useState(""),
    [codeExpired, setCodeExpired] = useState(false),
    [busy, setBusy] = useState(false);
  const save = async (event: FormEvent) => {
    event.preventDefault();
    setError("");
    setCodeExpired(false);
    if (!/^\d{4}$/.test(pin) || pin !== confirmation) {
      setError("Digite o mesmo PIN de 4 números nos dois campos.");
      return;
    }
    if (isTrivialPatientPin(pin)) {
      setError(`Esse PIN é fácil de adivinhar. ${PATIENT_PIN_RULE_TEXT}`);
      return;
    }
    setBusy(true);
    try {
      const result = await patientAuthRequest<PatientSession>("/pin", { pin, confirmation });
      auth?.accept(result);
      setPin("");
      setConfirmation("");
      onSaved?.(result);
    } catch (failure) {
      const code = failure instanceof Error ? failure.message : "";
      // Só a confirmação vencida (authentication_required) pede um novo código; outra
      // recusa deixa o paciente tentar de novo aqui, sem perder o código confirmado.
      setCodeExpired(code === "authentication_required");
      setError(
        code === "pin_too_simple"
          ? `Esse PIN é fácil de adivinhar. ${PATIENT_PIN_RULE_TEXT}`
          : code === "authentication_required"
            ? "A confirmação pelo WhatsApp vale por 10 minutos e já venceu. Receba um novo código para criar o PIN."
            : patientLoginSafeError(failure),
      );
    } finally {
      setBusy(false);
    }
  };
  return (
    <form noValidate onSubmit={(event) => void save(event)} className="space-y-4">
      {heading ? (
        <h2 className="text-xl font-semibold">{reset ? "Crie um novo PIN" : "Crie seu PIN"}</h2>
      ) : null}
      <p className="text-sm text-muted-foreground">
        Escolha quatro números. Depois, para entrar em qualquer aparelho, basta digitar seu CPF e
        este PIN. {PATIENT_PIN_RULE_TEXT}
      </p>
      <label className="block">
        PIN de 4 números
        <Input
          aria-label="PIN de 4 números"
          type="password"
          inputMode="numeric"
          autoComplete="new-password"
          pattern="[0-9]{4}"
          maxLength={4}
          value={pin}
          aria-invalid={error ? true : undefined}
          onChange={(event) => setPin(pinDigits(event.target.value))}
          required
        />
      </label>
      <label className="block">
        Repita o PIN
        <Input
          aria-label="Repita o PIN"
          type="password"
          inputMode="numeric"
          autoComplete="new-password"
          pattern="[0-9]{4}"
          maxLength={4}
          value={confirmation}
          aria-invalid={error ? true : undefined}
          onChange={(event) => setConfirmation(pinDigits(event.target.value))}
          required
        />
      </label>
      {error ? <p role="alert">{error}</p> : null}
      <Button type="submit" disabled={busy} className={heading ? undefined : "min-h-12 w-full"}>
        {busy ? "Salvando…" : "Salvar PIN"}
      </Button>
      {codeExpired && onCodeExpired ? (
        <Button type="button" variant="outline" className="w-full" onClick={onCodeExpired}>
          Receber novo código no WhatsApp
        </Button>
      ) : null}
    </form>
  );
}
