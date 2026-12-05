import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import {
  DEGUSTACAO_PADRAO,
  type DegustacaoKind,
  degustacaoErrorText,
  degustacaoModeText,
  fetchDegustacaoSettings,
  setDegustacaoSettings,
} from "@/lib/eva/clinic-degustacao";

// Tela da Diretoria: modo da degustação do produto. Padrão do dono (26/10):
// 1 consulta. Só a Diretoria vê (o banco devolve allowed=false para os demais).

export function ClinicDegustacaoSettingsCard({ empresaId }: { empresaId: string }) {
  const settings = useQuery({
    queryKey: ["eva-clinic-degustacao-settings", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: async () => {
      try {
        return await fetchDegustacaoSettings(empresaId);
      } catch {
        return null;
      }
    },
  });
  const [kind, setKind] = useState<DegustacaoKind | null>(null);
  const [days, setDays] = useState("7");
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState("");
  const [error, setError] = useState("");

  const current = settings.data;
  if (!current) return null;
  const chosen = kind ?? current.kind ?? DEGUSTACAO_PADRAO;
  const dayCount = Number(days);
  const ready =
    reason.trim().length >= 3 &&
    (chosen === "CONSULTA" || (Number.isInteger(dayCount) && dayCount >= 1 && dayCount <= 30));

  async function save() {
    if (!ready || busy) return;
    setBusy(true);
    setError("");
    try {
      const saved = await setDegustacaoSettings(
        empresaId,
        chosen,
        chosen === "DIAS" ? dayCount : 7,
        reason.trim(),
      );
      setReason("");
      setKind(null);
      setNotice(`Degustação agora: ${degustacaoModeText(saved)}. Vale para as próximas.`);
      void settings.refetch();
    } catch (failure) {
      setError(degustacaoErrorText(failure));
    } finally {
      setBusy(false);
    }
  }

  return (
    <GlassCard className="space-y-3 p-4 sm:p-5">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="font-semibold">Degustação do produto</h2>
          <p className="mt-1 text-xs text-muted-foreground">
            Em vigor: {degustacaoModeText(current)}
            {current.configured ? "" : " (padrão)"}. Mudar só vale para as próximas degustações; as
            já concedidas não mudam.
          </p>
        </div>
        <StatusBadge tone={current.enabled ? "success" : "neutral"}>
          {current.enabled ? "Ligada" : "Desligada"}
        </StatusBadge>
      </div>
      <div
        className="flex flex-wrap items-center gap-2"
        role="radiogroup"
        aria-label="Modo da degustação"
      >
        <Button
          type="button"
          size="sm"
          role="radio"
          aria-checked={chosen === "CONSULTA"}
          variant={chosen === "CONSULTA" ? "default" : "outline"}
          onClick={() => setKind("CONSULTA")}
        >
          1 consulta (padrão)
        </Button>
        <Button
          type="button"
          size="sm"
          role="radio"
          aria-checked={chosen === "DIAS"}
          variant={chosen === "DIAS" ? "default" : "outline"}
          onClick={() => setKind("DIAS")}
        >
          Dias de acesso
        </Button>
        {chosen === "DIAS" ? (
          <Input
            aria-label="Dias de degustação"
            inputMode="numeric"
            className="w-20"
            value={days}
            onChange={(event) => setDays(event.target.value.replace(/\D/g, "").slice(0, 2))}
          />
        ) : null}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        <Input
          aria-label="Motivo da mudança da degustação"
          placeholder="Motivo (obrigatório)"
          className="min-w-0 flex-1"
          value={reason}
          onChange={(event) => setReason(event.target.value)}
        />
        <Button
          type="button"
          size="sm"
          disabled={!ready || busy || !current.enabled}
          onClick={() => void save()}
        >
          {busy ? "Salvando…" : "Salvar"}
        </Button>
      </div>
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
      {notice ? (
        <p role="status" className="text-sm text-muted-foreground">
          {notice}
        </p>
      ) : null}
    </GlassCard>
  );
}
