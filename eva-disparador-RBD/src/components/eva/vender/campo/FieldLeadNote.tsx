import { cn } from "@/lib/utils";
import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  CAMPO_SEM_INTERNET,
  CampoOfflineError,
  clearFieldLeadDraft,
  loadFieldLeadDraft,
  loadFieldLeadPhoneHint,
  noteFieldLead,
  saveFieldLeadDraft,
  type FieldLeadNoteResult,
} from "@/lib/eva/vender/campo-client";
import {
  CONTACT_NOTE_MESSAGES,
  FOCUS_CLASS,
  SECONDARY_BTN,
  CARD_CLASS,
} from "@/components/eva/vender/campo/helpers";
import { useOnline } from "@/components/eva/vender/campo/useOnline";

/** "Anotar contato": nome e WhatsApp em uma tela. O que foi digitado fica em rascunho local. */
export function FieldLeadNote({ empresaId }: { empresaId: string }) {
  const online = useOnline();
  const [draft, setDraft] = useState(() => loadFieldLeadDraft());
  const [phoneHint] = useState(() => loadFieldLeadPhoneHint());
  const [pending, setPending] = useState(false);
  const [message, setMessage] = useState<{ text: string; tone: "ok" | "erro" } | null>(null);

  useEffect(() => {
    saveFieldLeadDraft(draft);
  }, [draft]);

  const phoneDigits = draft.phone.replace(/\D/g, "");
  const canSend = draft.name.trim().length >= 2 && phoneDigits.length >= 10 && !pending;

  async function submit() {
    if (!online) {
      setMessage({ text: CAMPO_SEM_INTERNET, tone: "erro" });
      return;
    }
    setPending(true);
    setMessage(null);
    try {
      const result = await noteFieldLead(empresaId, draft);
      setMessage({
        text: CONTACT_NOTE_MESSAGES[result],
        tone: result === "criado" ? "ok" : "erro",
      });
      if (result === "criado") {
        clearFieldLeadDraft();
        setDraft({ name: "", phone: "" });
      }
    } catch (cause) {
      setMessage({
        text:
          cause instanceof CampoOfflineError
            ? CAMPO_SEM_INTERNET
            : "Não foi possível anotar agora. Seu texto continua aqui; tente de novo.",
        tone: "erro",
      });
    } finally {
      setPending(false);
    }
  }

  return (
    <section aria-labelledby="campo-anotar" className={cn("space-y-3", CARD_CLASS)}>
      <h2 id="campo-anotar" className="text-base font-semibold text-foreground">
        Anotar contato
      </h2>
      <div className="space-y-2">
        <Label htmlFor="campo-lead-nome">Nome</Label>
        <Input
          id="campo-lead-nome"
          className={cn("min-h-11", FOCUS_CLASS)}
          autoComplete="off"
          value={draft.name}
          onChange={(event) => setDraft((d) => ({ ...d, name: event.target.value }))}
        />
      </div>
      <div className="space-y-2">
        <Label htmlFor="campo-lead-whatsapp">WhatsApp</Label>
        <Input
          id="campo-lead-whatsapp"
          className={cn("min-h-11", FOCUS_CLASS)}
          type="tel"
          inputMode="tel"
          autoComplete="off"
          placeholder="(41) 99999-0000"
          value={draft.phone}
          onChange={(event) => setDraft((d) => ({ ...d, phone: event.target.value }))}
        />
        {phoneHint && !draft.phone ? (
          <p className="text-xs text-muted-foreground">
            Rascunho anterior: telefone final {phoneHint}. Digite o número de novo.
          </p>
        ) : null}
      </div>
      {!online ? (
        <p role="alert" className="text-sm text-foreground">
          {CAMPO_SEM_INTERNET}
        </p>
      ) : null}
      {message ? (
        <p
          role={message.tone === "erro" ? "alert" : "status"}
          className={
            message.tone === "erro" ? "text-sm text-destructive" : "text-sm text-foreground"
          }
        >
          {message.text}
        </p>
      ) : null}
      <Button
        variant="outline"
        className={cn(SECONDARY_BTN, "w-full")}
        disabled={!canSend}
        onClick={() => void submit()}
      >
        {pending ? "Anotando…" : "Anotar contato"}
      </Button>
    </section>
  );
}
