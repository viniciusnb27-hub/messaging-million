import { useEffect, useState } from "react";
import { evaRpc } from "@/integrations/supabase/rpc";

// Origem do contato (canal, campanha, centro de custo e dono) gravada pela captação
// (Edges lead-intake e meta-leads-webhook). Só leitura; sem origem registrada, não aparece.
type Origin = {
  channel: string;
  owner_key: string;
  cost_center_key: string | null;
  utm_source: string | null;
  utm_medium: string | null;
  utm_campaign: string | null;
  first_touch_at: string;
  touches: number;
  has_consent: boolean;
};

const CHANNEL_LABELS: Record<string, string> = {
  ANUNCIO_META: "Anúncio Meta (Facebook/Instagram)",
  ANUNCIO_GOOGLE: "Anúncio Google",
  SITE: "Site",
  LANDING: "Landing page",
  REDES: "Redes sociais",
  WHATSAPP: "WhatsApp",
};

const OWNER_LABELS: Record<string, string> = { EVA_INTERNO: "Eva (fluxo interno)" };

type Props = { empresaId: string; leadId: string };

export function LeadOrigin({ empresaId, leadId }: Props) {
  const [origin, setOrigin] = useState<Origin | null>(null);

  useEffect(() => {
    let active = true;
    void evaRpc("eva_crm_lead_acquisition", {
      p_empresa_id: empresaId,
      p_lead_ids: [leadId],
    }).then(({ data, error }) => {
      if (!active || error || !Array.isArray(data)) return;
      setOrigin((data[0] as Origin | undefined) ?? null);
    });
    return () => {
      active = false;
    };
  }, [empresaId, leadId]);

  if (!origin) return null;
  const rows: Array<[string, string]> = [
    ["Canal de origem", CHANNEL_LABELS[origin.channel] ?? origin.channel],
    ["Campanha", origin.utm_campaign ?? "—"],
    ["Centro de custo", origin.cost_center_key ?? "—"],
    ["Dono", OWNER_LABELS[origin.owner_key] ?? origin.owner_key],
    ["Fonte / mídia", [origin.utm_source, origin.utm_medium].filter(Boolean).join(" / ") || "—"],
    [
      "Primeira entrada",
      `${new Date(origin.first_touch_at).toLocaleString("pt-BR")}${
        origin.touches > 1 ? ` (${origin.touches} entradas)` : ""
      }`,
    ],
    ["Consentimento LGPD", origin.has_consent ? "Registrado" : "Não registrado"],
  ];

  return (
    <div className="rounded-md border p-3 sm:col-span-2" data-testid="lead-origin">
      <p className="mb-2 text-sm font-medium">Origem do contato</p>
      <dl className="grid gap-x-4 gap-y-1 text-sm sm:grid-cols-2">
        {rows.map(([label, value]) => (
          <div key={label} className="flex min-w-0 justify-between gap-2 sm:block">
            <dt className="text-muted-foreground">{label}</dt>
            <dd className="truncate text-right sm:text-left">{value}</dd>
          </div>
        ))}
      </dl>
    </div>
  );
}
