import { Check, Copy } from "lucide-react";
import { useEffect, useRef, useState } from "react";

/**
 * Copia o texto para a área de transferência. Usa a API moderna e, se ela
 * não existir ou falhar (navegador antigo, página sem HTTPS), cai para o
 * método com textarea escondido.
 */
export async function copyText(value: string): Promise<boolean> {
  try {
    if (typeof navigator !== "undefined" && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(value);
      return true;
    }
  } catch {
    // Continua no método alternativo abaixo.
  }
  if (typeof document === "undefined") return false;
  const textarea = document.createElement("textarea");
  textarea.value = value;
  textarea.setAttribute("readonly", "");
  textarea.style.position = "fixed";
  textarea.style.opacity = "0";
  document.body.append(textarea);
  textarea.select();
  try {
    return typeof document.execCommand === "function" && document.execCommand("copy");
  } catch {
    return false;
  } finally {
    textarea.remove();
  }
}

export type CopyState = "idle" | "copied" | "failed";

export function CopyButton({
  value,
  label,
  copiedLabel = "Copiado!",
  failedMessage = "Não deu para copiar. Toque e segure o código para copiar manualmente.",
  copiedMessage,
  resetAfterMs = 3000,
  className = "sc-button sc-button-primary",
}: {
  value: string;
  label: string;
  copiedLabel?: string;
  copiedMessage?: string;
  failedMessage?: string;
  resetAfterMs?: number;
  className?: string;
}) {
  const [state, setState] = useState<CopyState>("idle");
  const timer = useRef<number | undefined>(undefined);

  useEffect(() => () => window.clearTimeout(timer.current), []);

  const handleClick = async () => {
    const copied = await copyText(value);
    setState(copied ? "copied" : "failed");
    window.clearTimeout(timer.current);
    if (copied) {
      timer.current = window.setTimeout(() => setState("idle"), resetAfterMs);
    }
  };

  return (
    <div className="sc-copy">
      <button
        type="button"
        className={`${className}${state === "copied" ? " is-copied" : ""}`}
        data-state={state}
        onClick={() => void handleClick()}
      >
        {state === "copied" ? <Check size={18} aria-hidden /> : <Copy size={18} aria-hidden />}
        <span>{state === "copied" ? copiedLabel : label}</span>
      </button>
      <p
        className={state === "failed" ? "sc-copy-feedback is-error" : "sc-copy-feedback"}
        role="status"
        aria-live="polite"
      >
        {state === "copied"
          ? (copiedMessage ?? copiedLabel)
          : state === "failed"
            ? failedMessage
            : ""}
      </p>
    </div>
  );
}
