import { useCallback, useEffect, useState } from "react";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import {
  type LsxProfileMirrorDetail,
  fetchLsxProfileMirrorDetail,
  lsxProfileMirrorErrorText,
  lsxProfileMirrorText,
  requestLsxProfileMirror,
} from "@/lib/eva/clinic-lsx-profile-mirror";

// "Reenviar cadastro para a LSX" on the existing client card (C-Level only). The EVA is the
// source of the patient's name, e-mail and phone; the database refuses anyone else and for
// them this card renders nothing.

const TONE = {
  PENDING: "info",
  RUNNING: "info",
  SUCCEEDED: "success",
  SKIPPED: "warning",
  FAILED: "danger",
} as const;

export function ClinicLsxProfileMirrorCard({
  empresaId,
  clientId,
}: {
  empresaId: string;
  clientId: string;
}) {
  const [detail, setDetail] = useState<LsxProfileMirrorDetail | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const load = useCallback(async () => {
    try {
      setDetail(await fetchLsxProfileMirrorDetail(empresaId, clientId));
    } catch {
      setDetail(null);
    }
  }, [empresaId, clientId]);

  useEffect(() => {
    if (empresaId && clientId) void load();
  }, [empresaId, clientId, load]);

  const open = detail?.job?.status === "PENDING" || detail?.job?.status === "RUNNING";
  // While the worker has the job, re-read every 10 s.
  useEffect(() => {
    if (!open) return;
    const timer = window.setInterval(() => void load(), 10_000);
    return () => window.clearInterval(timer);
  }, [open, load]);

  if (!detail || !detail.linked) return null;

  async function resend() {
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      await requestLsxProfileMirror(empresaId, clientId);
      await load();
    } catch (failure) {
      setError(lsxProfileMirrorErrorText(failure));
    } finally {
      setBusy(false);
    }
  }

  const job = detail.job;
  return (
    <GlassCard className="p-5">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="font-semibold">Cadastro na LSX — MobiMedical</h2>
        {job ? (
          <StatusBadge tone={TONE[job.status]}>{lsxProfileMirrorText(job)}</StatusBadge>
        ) : null}
      </div>
      <p className="mt-2 text-sm text-muted-foreground">
        A EVA manda no nome, e-mail e telefone do paciente. Só vai para a LSX o que está confirmado
        na EVA (telefone por código no WhatsApp). O CPF não muda.
      </p>
      {job ? (
        <p className="mt-1 text-xs text-muted-foreground">
          Último envio: {new Date(job.updatedAt).toLocaleString("pt-BR")}
        </p>
      ) : null}
      {!detail.enabled ? (
        <p className="mt-2 text-sm text-muted-foreground">
          O espelhamento está desligado (flag eva.clinic_lsx_phone_mirror).
        </p>
      ) : null}
      <div className="mt-4">
        <Button
          type="button"
          variant="outline"
          disabled={busy || open || !detail.enabled}
          onClick={() => void resend()}
        >
          Reenviar cadastro para a LSX
        </Button>
      </div>
      {error ? (
        <p role="alert" className="mt-3 text-sm text-destructive">
          {error}
        </p>
      ) : null}
    </GlassCard>
  );
}
