import { CheckCheck } from "lucide-react";

/** Prévia no formato do WhatsApp: balão verde de mensagem enviada, com hora e confirmação. */
export function WhatsAppBubble({ text, label }: { text: string; label?: string }) {
  return (
    <div
      className="rounded-2xl bg-muted/60 p-3"
      data-testid="whatsapp-preview"
      aria-label={label ?? "Prévia da mensagem no WhatsApp"}
    >
      <div className="ml-auto max-w-[85%] rounded-lg rounded-tr-none bg-success/25 px-3 py-2 text-sm text-foreground shadow-sm">
        {label ? <p className="mb-1 text-[11px] font-semibold opacity-70">{label}</p> : null}
        <p className="whitespace-pre-wrap break-words">{text}</p>
        <p className="mt-1 flex items-center justify-end gap-1 text-[11px] opacity-60">
          09:00 <CheckCheck className="h-3.5 w-3.5 text-info" aria-hidden />
        </p>
      </div>
    </div>
  );
}
