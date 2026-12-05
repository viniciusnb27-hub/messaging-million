import { useMemo, useState } from "react";
import { Copy } from "lucide-react";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import {
  buildWhatsAppUtmLink,
  isValidWhatsAppNumber,
  type AcquisitionUtm,
} from "@/lib/eva/v11/acquisition";

function CopyBlock({ value }: { value: string }) {
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(value);
      toast.success("Copiado", { description: "Link de WhatsApp" });
    } catch {
      toast.error("Não deu para copiar", { description: "Selecione o texto e copie à mão." });
    }
  };
  return (
    <div className="space-y-1.5">
      <div className="flex items-center justify-between gap-2">
        <Label>Link de WhatsApp</Label>
        <Button type="button" size="sm" variant="outline" onClick={() => void copy()}>
          <Copy />
          Copiar
        </Button>
      </div>
      <Textarea
        readOnly
        value={value}
        data-testid="acq-whatsapp-link"
        className="min-h-[5rem] resize-none font-mono text-xs"
        onFocus={(event) => event.currentTarget.select()}
      />
    </div>
  );
}

/** Ferramenta compacta: link de WhatsApp com UTM para colar em anúncios, bio e site. */
export function TrackingLinksTool() {
  const [utm, setUtm] = useState<AcquisitionUtm>({
    source: "instagram",
    medium: "social",
    campaign: "",
  });
  const [phone, setPhone] = useState("");
  const [message, setMessage] = useState("Oi! Quero saber da MobiMedical.");
  const ready = utm.campaign.trim().length > 0 && isValidWhatsAppNumber(phone);
  const link = useMemo(
    () => (ready ? buildWhatsAppUtmLink({ phone, message, utm }) : null),
    [ready, phone, message, utm],
  );
  const field = (key: keyof AcquisitionUtm, label: string, placeholder: string) => (
    <div className="space-y-1.5">
      <Label htmlFor={`acq-utm-${key}`}>{label}</Label>
      <Input
        id={`acq-utm-${key}`}
        value={utm[key] ?? ""}
        placeholder={placeholder}
        onChange={(event) => setUtm((current) => ({ ...current, [key]: event.target.value }))}
      />
    </div>
  );
  return (
    <div data-testid="acq-links-tool">
      <GlassCard className="space-y-4 p-4 sm:p-5">
        <p className="text-sm text-muted-foreground">
          Gere o link de WhatsApp com rastreio para cada anúncio. Os contatos que chegarem por ele
          aparecem no painel com a campanha certa.
        </p>
        <div className="grid gap-3 sm:grid-cols-3">
          {field("campaign", "Campanha", "ex.: mei_curitiba_out")}
          {field("source", "Origem", "instagram, facebook, google")}
          {field("medium", "Meio", "social, cpc, bio")}
        </div>
        <div className="grid gap-3 sm:grid-cols-2">
          <div className="space-y-1.5">
            <Label htmlFor="acq-phone">WhatsApp da Eva</Label>
            <Input
              id="acq-phone"
              inputMode="tel"
              value={phone}
              placeholder="41 99999-9999"
              onChange={(event) => setPhone(event.target.value)}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="acq-message">Mensagem inicial</Label>
            <Input
              id="acq-message"
              value={message}
              onChange={(event) => setMessage(event.target.value)}
            />
          </div>
        </div>
        {link ? (
          <CopyBlock value={link} />
        ) : (
          <p className="text-sm text-muted-foreground">
            Preencha a campanha e o número do WhatsApp (com DDD) para gerar o link.
          </p>
        )}
      </GlassCard>
    </div>
  );
}
