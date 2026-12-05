import { useEffect, useId, useRef, useState } from "react";
import { Check, Copy } from "lucide-react";
import { isSafePatientPaymentUrl, type PatientPix } from "@/lib/patient-plan-client";

function expiresLabel(value: string | null) {
  if (!value) return null;
  const parsed = new Date(value);
  if (Number.isNaN(parsed.getTime())) return null;
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(parsed);
}

/** Seconds left until the PIX expires, ticking every second (null when there is no expiry). */
function useSecondsLeft(expiresAt: string | null | undefined) {
  const target = expiresAt ? Date.parse(expiresAt) : Number.NaN;
  const [now, setNow] = useState(() => Date.now());
  const valid = !Number.isNaN(target);
  const over = valid && target <= now;
  useEffect(() => {
    if (!valid || over) return;
    const timer = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, [valid, over]);
  if (!valid) return null;
  return Math.max(0, Math.ceil((target - now) / 1000));
}

function countdownLabel(seconds: number) {
  const minutes = Math.floor(seconds / 60);
  return `${minutes}:${String(seconds % 60).padStart(2, "0")}`;
}

/**
 * The first PIX on the portal itself: QR code, "copia e cola" and a copy
 * button. The Asaas invoice ("Abrir fatura") stays as the alternative.
 */
export function PatientPixPayment({
  pix,
  paymentUrl,
  amount,
  dueLabel,
  card = false,
}: {
  pix: PatientPix | null | undefined;
  paymentUrl: string | null | undefined;
  /** Optional context shown at the top of the card (already formatted). */
  amount?: string | null;
  dueLabel?: string | null;
  /** Cartão recorrente (flag eva.pagamento_cartao): só o link da fatura do Asaas, sem PIX. */
  card?: boolean;
}) {
  const fieldId = useId();
  const field = useRef<HTMLTextAreaElement>(null);
  const [copied, setCopied] = useState<"ok" | "select" | null>(null);
  const secondsLeft = useSecondsLeft(pix?.expiresAt);
  const invoiceUrl = isSafePatientPaymentUrl(paymentUrl) ? paymentUrl : null;
  if (!pix && !invoiceUrl) return null;

  const copy = async () => {
    if (!pix) return;
    try {
      if (!navigator.clipboard?.writeText) throw new Error("clipboard_unavailable");
      await navigator.clipboard.writeText(pix.copyPaste);
      setCopied("ok");
    } catch {
      // No clipboard permission (or an old browser): select the code so the
      // patient can copy it by hand.
      field.current?.focus();
      field.current?.select();
      setCopied("select");
    }
  };

  const expires = pix ? expiresLabel(pix.expiresAt) : null;
  // A QR code past its time is refused by the bank app; the Asaas invoice
  // (or a page refresh, which reads the QR again) still works.
  const expired = secondsLeft === 0;
  const showPix = Boolean(pix) && !expired;
  return (
    <div
      className="patient-pix"
      role="group"
      aria-label={card && !pix ? "Pagamento com cartão" : "Pagamento com PIX"}
    >
      {amount || dueLabel ? (
        <div className="patient-pix-summary">
          {amount ? <strong className="patient-pix-amount">{amount}</strong> : null}
          {dueLabel ? <span className="patient-pix-due">{dueLabel}</span> : null}
        </div>
      ) : null}
      {expired ? (
        <p role="status" className="patient-muted text-sm">
          Este QR code do PIX venceu. {invoiceUrl ? "Use “Pagar com PIX” abaixo ou gere" : "Gere"}{" "}
          um novo código.
        </p>
      ) : null}
      {expired ? (
        <button type="button" className="patient-button" onClick={() => window.location.reload()}>
          Gerar novo PIX
        </button>
      ) : null}
      {pix && showPix ? (
        <div className="patient-pix-body">
          <img
            className="patient-pix-qrcode"
            src={`data:image/png;base64,${pix.qrCodeBase64}`}
            alt="QR code do PIX"
            width={220}
            height={220}
          />
          <div className="patient-pix-details">
            <label className="patient-pix-label" htmlFor={fieldId}>
              PIX copia e cola
            </label>
            <textarea
              id={fieldId}
              ref={field}
              className="patient-pix-code"
              readOnly
              rows={2}
              value={pix.copyPaste}
              onFocus={(event) => event.currentTarget.select()}
            />
            <button type="button" className="patient-button" onClick={() => void copy()}>
              {copied === "ok" ? <Check aria-hidden="true" /> : <Copy aria-hidden="true" />}
              {copied === "ok" ? "Código copiado" : "Copiar código PIX"}
            </button>
            {/* Always mounted, so screen readers announce the change of text. */}
            <p role="status" aria-live="polite" className="patient-pix-note">
              {copied === "select"
                ? "Não foi possível copiar automaticamente. O código está selecionado: copie com o menu do aparelho."
                : copied === "ok"
                  ? "Código copiado. Cole no app do seu banco, na opção PIX copia e cola."
                  : ""}
            </p>
            {secondsLeft !== null ? (
              <p className="patient-pix-note" aria-live="off">
                Expira em {countdownLabel(secondsLeft)}
                {expires ? ` (válido até ${expires})` : ""}.
              </p>
            ) : null}
          </div>
        </div>
      ) : null}
      {invoiceUrl ? (
        <a
          className={showPix ? "patient-button-secondary patient-pix-alt" : "patient-button"}
          href={invoiceUrl}
          target="_blank"
          rel="noopener noreferrer"
        >
          {showPix ? "Abrir fatura" : card && !pix ? "Pagar com cartão" : "Pagar com PIX"}
        </a>
      ) : null}
    </div>
  );
}
