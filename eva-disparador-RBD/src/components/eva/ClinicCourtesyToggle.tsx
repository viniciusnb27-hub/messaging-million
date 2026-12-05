import { useState } from "react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import {
  clinicCourtesyErrorText,
  clinicCourtesySetSummary,
  setClinicCourtesy,
} from "@/lib/eva/clinic-courtesy";

// "Cortesia: ativar/desativar" (20261026200100), Diretoria only: the database refuses
// anyone else. Turning on accepts 1 to 100 clients (the batch of LSX imports); turning
// off is one client at a time (coordination contract: nobody revokes in batch).

export function ClinicCourtesyToggle({
  empresaId,
  clientIds,
  enable,
  label,
  subject,
  size = "sm",
  onDone,
}: {
  empresaId: string;
  clientIds: string[];
  /** true: "ativar"; false: "desativar". */
  enable: boolean;
  label?: string;
  /** Who is affected, for the confirmation text. */
  subject: string;
  size?: "sm" | "default";
  onDone?: (summary: string) => void;
}) {
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [days, setDays] = useState("30");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const dayCount = Number(days);
  const daysReady = !enable || (Number.isInteger(dayCount) && dayCount >= 1 && dayCount <= 365);
  const ready = reason.trim().length >= 3 && daysReady && clientIds.length > 0;
  const text = label ?? (enable ? "Cortesia: ativar" : "Cortesia: desativar");

  async function confirm() {
    if (!ready || busy) return;
    setBusy(true);
    setError("");
    try {
      const result = await setClinicCourtesy(
        empresaId,
        clientIds,
        enable,
        reason.trim(),
        enable ? dayCount : 30,
      );
      setOpen(false);
      setReason("");
      onDone?.(clinicCourtesySetSummary(result));
    } catch (failure) {
      setError(clinicCourtesyErrorText(failure));
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <Button
        type="button"
        size={size}
        variant={enable ? "default" : "outline"}
        disabled={clientIds.length === 0}
        onClick={() => {
          setError("");
          setOpen(true);
        }}
      >
        {text}
      </Button>
      <Dialog open={open} onOpenChange={(next) => !busy && setOpen(next)}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>{enable ? "Ativar cortesia" : "Desativar cortesia"}</DialogTitle>
            <DialogDescription>
              {enable
                ? `${subject}: ativa agora o plano de cortesia, libera o pronto atendimento e ativa na LSX. Quem já paga um plano não muda.`
                : `${subject}: encerra a cortesia agora, corta o pronto atendimento e inativa na LSX. Volta a ser oportunidade (segue recebendo a oferta do plano). Quem paga um plano próprio não muda.`}
            </DialogDescription>
          </DialogHeader>
          <div className="space-y-3">
            {enable ? (
              <label className="flex items-center gap-2 text-sm">
                <span>Prazo (dias)</span>
                <Input
                  aria-label="Prazo da cortesia em dias"
                  inputMode="numeric"
                  className="w-24"
                  value={days}
                  onChange={(event) => setDays(event.target.value.replace(/\D/g, "").slice(0, 3))}
                />
              </label>
            ) : null}
            <Input
              aria-label="Motivo da cortesia"
              placeholder="Motivo (obrigatório)"
              value={reason}
              onChange={(event) => setReason(event.target.value)}
            />
            {error ? (
              <p role="alert" className="text-sm text-destructive">
                {error}
              </p>
            ) : null}
          </div>
          <DialogFooter className="gap-2">
            <Button type="button" variant="outline" disabled={busy} onClick={() => setOpen(false)}>
              Voltar
            </Button>
            <Button type="button" disabled={!ready || busy} onClick={() => void confirm()}>
              {busy ? "Aplicando…" : "Confirmar"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
