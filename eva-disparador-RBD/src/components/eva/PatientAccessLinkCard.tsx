import { useRef, useState } from "react";
import { KeyRound } from "lucide-react";
import { toast } from "sonner";
import { GlassCard } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import {
  confirmAuthReconcile,
  normalizeCpf,
  previewAuthReconcile,
  validCpf,
  validReason,
  type ReconcilePreview,
} from "@/lib/eva/clinic-auth-reconcile";

/**
 * Ligar o login do paciente a esta ficha (só Diretoria; o banco confere de novo).
 * Usa as mesmas funções da antiga tela de reconciliação, já limitadas a este cliente.
 * Não concede consulta nem plano: só liga o acesso à ficha.
 */
export function PatientAccessLinkCard({
  empresaId,
  clientId,
}: {
  empresaId: string;
  clientId: string;
}) {
  const [open, setOpen] = useState(false);
  const [cpf, setCpf] = useState("");
  const [preview, setPreview] = useState<ReconcilePreview | null>(null);
  const [reason, setReason] = useState("");
  const [acknowledged, setAcknowledged] = useState(false);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const keyRef = useRef<string | null>(null);

  const reset = () => {
    setCpf("");
    setPreview(null);
    setReason("");
    setAcknowledged(false);
    setMessage(null);
    keyRef.current = null;
  };

  const candidate = preview?.candidates.find((c) => c.clientId === clientId) ?? null;

  const locate = async () => {
    if (busy) return;
    if (!validCpf(cpf)) {
      setMessage("Informe um CPF válido.");
      return;
    }
    setBusy(true);
    setMessage(null);
    setPreview(null);
    try {
      const result = await previewAuthReconcile(empresaId, normalizeCpf(cpf));
      keyRef.current = window.crypto.randomUUID();
      setPreview(result);
      if (!result.candidates.some((c) => c.clientId === clientId)) {
        setMessage("Este cliente não corresponde ao login encontrado. Nada foi alterado.");
      }
    } catch {
      setMessage("Não foi possível localizar o acesso deste paciente.");
    } finally {
      setBusy(false);
    }
  };

  const confirm = async () => {
    if (busy || !preview || !candidate || candidate.blocked || !keyRef.current) return;
    setBusy(true);
    setMessage(null);
    try {
      await confirmAuthReconcile({
        empresaId: preview.empresaId,
        userId: preview.userId,
        clientId,
        expectedFingerprint: preview.fingerprint,
        reason,
        idempotencyKey: keyRef.current,
      });
      toast.success("Acesso do paciente ligado à ficha.");
      setDone(true);
      setOpen(false);
      reset();
    } catch {
      setMessage("Não foi possível ligar o acesso. Tente de novo.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <GlassCard className="space-y-3 p-5">
      <div className="flex items-center gap-2">
        <KeyRound className="size-5 text-primary" />
        <h2 className="font-semibold">Acesso do paciente</h2>
      </div>
      {done ? (
        <p role="status" className="text-sm text-muted-foreground">
          Acesso ligado a esta ficha.
        </p>
      ) : null}
      {!open ? (
        <>
          <p className="text-sm text-muted-foreground">
            Se o paciente entrou no portal e não aparece nesta ficha, ligue o login dele aqui.
          </p>
          <Button variant="outline" className="w-full sm:w-auto" onClick={() => setOpen(true)}>
            Ligar acesso do paciente
          </Button>
        </>
      ) : (
        <div className="space-y-3">
          <Input
            value={cpf}
            disabled={busy}
            onChange={(e) => {
              setCpf(e.target.value);
              setPreview(null);
              setMessage(null);
            }}
            placeholder="CPF do paciente"
            aria-label="CPF do paciente"
            inputMode="numeric"
          />
          {message ? <p className="text-sm text-muted-foreground">{message}</p> : null}
          {candidate ? (
            <div className="space-y-3">
              <p className="text-sm">
                Login encontrado: <span className="font-medium">{preview?.displayName}</span> · CPF{" "}
                {preview?.cpfMasked}
                {candidate.blocked ? " · bloqueado" : ""}
              </p>
              <Textarea
                aria-label="Justificativa"
                value={reason}
                disabled={busy}
                onChange={(e) => setReason(e.target.value)}
                placeholder="Justificativa (15 a 500 caracteres)"
                maxLength={500}
              />
              <label className="flex items-start gap-2 text-sm">
                <Checkbox
                  aria-label="Confirmo que o login e o cliente são a mesma pessoa"
                  checked={acknowledged}
                  disabled={busy}
                  onCheckedChange={(value) => setAcknowledged(value === true)}
                />
                <span>
                  Confirmo que o login e o cliente são a mesma pessoa. Isto não libera consulta nem
                  plano.
                </span>
              </label>
            </div>
          ) : null}
          <div className="flex flex-col gap-2 sm:flex-row">
            {candidate ? (
              <Button
                className="w-full sm:w-auto"
                onClick={() => void confirm()}
                disabled={busy || candidate.blocked || !acknowledged || !validReason(reason)}
              >
                Ligar acesso
              </Button>
            ) : (
              <Button className="w-full sm:w-auto" onClick={() => void locate()} disabled={busy}>
                {busy ? "Consultando…" : "Localizar"}
              </Button>
            )}
            <Button
              variant="outline"
              className="w-full sm:w-auto"
              disabled={busy}
              onClick={() => {
                setOpen(false);
                reset();
              }}
            >
              Cancelar
            </Button>
          </div>
        </div>
      )}
    </GlassCard>
  );
}
