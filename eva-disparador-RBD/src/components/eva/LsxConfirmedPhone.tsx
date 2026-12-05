import { useEffect, useState } from "react";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import {
  fetchLsxConfirmedPhone,
  formatLsxPhone,
  type LsxConfirmedPhone as LsxConfirmedPhoneValue,
} from "@/lib/eva/clinic-lsx-cadastro";

// Telefone que o paciente confirmou na LSX (lido depois da consulta de degustação). Só mostra:
// o telefone de login/WhatsApp da EVA não muda por aqui; a troca segue pela confirmação com
// código nos dois números. Sem dado (ou sem acesso ao lead), não renderiza nada.

function useLsxConfirmedPhone(leadId: string | null | undefined) {
  const [value, setValue] = useState<LsxConfirmedPhoneValue | null>(null);
  useEffect(() => {
    let active = true;
    setValue(null);
    if (!leadId) return;
    fetchLsxConfirmedPhone(leadId)
      .then((result) => {
        if (active) setValue(result);
      })
      .catch(() => {
        if (active) setValue(null);
      });
    return () => {
      active = false;
    };
  }, [leadId]);
  return value;
}

function DifferentBadge() {
  return <StatusBadge tone="warning">Diferente do WhatsApp</StatusBadge>;
}

/** Linha compacta para o card do lead (CRM). */
export function LsxConfirmedPhoneLine({ leadId }: { leadId: string | null | undefined }) {
  const value = useLsxConfirmedPhone(leadId);
  if (!value) return null;
  return (
    <div
      aria-label="Telefone confirmado na LSX"
      className="mt-1 flex flex-wrap items-center gap-2 text-xs text-muted-foreground"
    >
      <span>Telefone confirmado na LSX: {formatLsxPhone(value.phone)}</span>
      {value.differsFromWhatsapp ? <DifferentBadge /> : null}
    </div>
  );
}

/** Cartão para a ficha do cliente (Visão 360). */
export function LsxConfirmedPhoneCard({ leadId }: { leadId: string | null | undefined }) {
  const value = useLsxConfirmedPhone(leadId);
  if (!value) return null;
  return (
    <GlassCard className="p-5">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="font-semibold">Telefone confirmado na LSX</h2>
        {value.differsFromWhatsapp ? <DifferentBadge /> : null}
      </div>
      <p className="mt-2 text-sm">{formatLsxPhone(value.phone)}</p>
      <p className="mt-2 text-sm text-muted-foreground">
        Lido da LSX depois da consulta de degustação. O telefone de entrada e o WhatsApp do paciente
        continuam os da EVA; para trocar, use a troca de telefone com código nos dois números.
      </p>
      {value.confirmedAt ? (
        <p className="mt-1 text-xs text-muted-foreground">
          Lido em {new Date(value.confirmedAt).toLocaleString("pt-BR")}
        </p>
      ) : null}
    </GlassCard>
  );
}
