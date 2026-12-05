import { LockKeyhole } from "lucide-react";
import { useId, useState, type FormEvent } from "react";
import { formatCpfCnpj, validateIdentifier } from "./document";
import { Spinner } from "./Notice";
import { StepHeading } from "./StepHeading";

export function IdentifierStep({
  value,
  onChange,
  onSubmit,
  loading,
  focusOnMount,
}: {
  value: string;
  onChange: (value: string) => void;
  onSubmit: (digits: string) => void;
  loading: boolean;
  focusOnMount?: boolean;
}) {
  const inputId = useId();
  const hintId = `${inputId}-hint`;
  const errorId = `${inputId}-error`;
  const [error, setError] = useState<string | null>(null);

  const handleSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const result = validateIdentifier(value);
    if (!result.valid) {
      setError(result.message);
      return;
    }
    setError(null);
    onSubmit(result.digits);
  };

  return (
    <form className="sc-step" onSubmit={handleSubmit} noValidate>
      <StepHeading
        eyebrow="Segunda via"
        title="Consulte suas parcelas"
        description="Digite o CPF ou CNPJ de quem assinou o contrato. Vamos mandar um código para o seu WhatsApp ou e-mail cadastrado."
        focusOnMount={focusOnMount}
      />
      <div className="sc-field">
        <label htmlFor={inputId}>CPF ou CNPJ</label>
        <input
          id={inputId}
          name="identifier"
          inputMode="numeric"
          autoComplete="off"
          enterKeyHint="send"
          placeholder="000.000.000-00"
          maxLength={18}
          value={value}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? `${hintId} ${errorId}` : hintId}
          onChange={(event) => {
            onChange(formatCpfCnpj(event.target.value));
            if (error) setError(null);
          }}
        />
        <span id={hintId} className="sc-hint">
          Só os números. Os pontos e traços aparecem sozinhos.
        </span>
        {error && (
          <span id={errorId} className="sc-field-error" role="alert">
            {error}
          </span>
        )}
      </div>
      <button
        type="submit"
        className="sc-button sc-button-primary sc-button-block"
        disabled={loading}
      >
        {loading ? <Spinner /> : <LockKeyhole size={18} aria-hidden />}
        <span>{loading ? "Enviando código..." : "Receber código de acesso"}</span>
      </button>
    </form>
  );
}
