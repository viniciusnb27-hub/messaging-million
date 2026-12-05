import { ArrowLeft } from "lucide-react";
import { useId, useState, type FormEvent } from "react";
import { Spinner } from "./Notice";
import { StepHeading } from "./StepHeading";

export function OtpStep({
  destination,
  onSubmit,
  onBack,
  onResend,
  loading,
  demoCode,
  focusOnMount,
}: {
  destination: string;
  onSubmit: (code: string) => void;
  onBack: () => void;
  onResend: () => void;
  loading: boolean;
  demoCode?: string;
  focusOnMount?: boolean;
}) {
  const inputId = useId();
  const errorId = `${inputId}-error`;
  const [code, setCode] = useState("");
  const [error, setError] = useState<string | null>(null);

  const handleSubmit = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (code.length !== 6) {
      setError("O código tem 6 números.");
      return;
    }
    setError(null);
    onSubmit(code);
  };

  return (
    <form className="sc-step" onSubmit={handleSubmit} noValidate>
      <StepHeading
        eyebrow="Confirmação"
        title="Digite o código"
        description={`Mandamos um código de 6 números para ${destination}. Ele vale por poucos minutos.`}
        focusOnMount={focusOnMount}
      />
      <div className="sc-field">
        <label htmlFor={inputId}>Código de segurança</label>
        <input
          id={inputId}
          className="sc-otp-input"
          name="otp"
          inputMode="numeric"
          autoComplete="one-time-code"
          enterKeyHint="go"
          placeholder="000000"
          maxLength={6}
          value={code}
          aria-invalid={error ? true : undefined}
          aria-describedby={error ? errorId : undefined}
          onChange={(event) => {
            setCode(event.target.value.replace(/\D/g, "").slice(0, 6));
            if (error) setError(null);
          }}
        />
        {error && (
          <span id={errorId} className="sc-field-error" role="alert">
            {error}
          </span>
        )}
      </div>
      {demoCode && <p className="sc-demo-tag">Demonstração: use o código {demoCode}.</p>}
      <button
        type="submit"
        className="sc-button sc-button-primary sc-button-block"
        disabled={loading}
      >
        {loading && <Spinner />}
        <span>{loading ? "Conferindo..." : "Acessar parcelas"}</span>
      </button>
      <div className="sc-inline-actions">
        <button type="button" className="sc-link-button" onClick={onBack} disabled={loading}>
          <ArrowLeft size={16} aria-hidden /> Trocar CPF ou CNPJ
        </button>
        <button type="button" className="sc-link-button" onClick={onResend} disabled={loading}>
          Não recebi o código
        </button>
      </div>
    </form>
  );
}
