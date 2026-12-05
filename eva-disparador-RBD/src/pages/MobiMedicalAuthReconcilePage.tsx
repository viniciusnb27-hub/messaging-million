import { useEffect, useRef, useState } from "react";
import { toast } from "sonner";
import { Alert, AlertDescription } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader } from "@/components/eva";
import { useUserRole } from "@/hooks/useUserRole";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  confirmAuthReconcile,
  normalizeCpf,
  previewAuthReconcile,
  validCpf,
  validReason,
  type ReconcilePreview,
} from "@/lib/eva/clinic-auth-reconcile";

function attemptKey() {
  if (!window.crypto?.randomUUID) throw new Error("secure_attempt_unavailable");
  return window.crypto.randomUUID();
}

export default function MobiMedicalAuthReconcilePage() {
  const { active, isCLevel, loading: roleLoading } = useUserRole();
  const userId = useAuthStore((state) => state.user?.id);
  const { empresas, loading: empresasLoading } = useAvailableEmpresas();
  const [empresaId, setEmpresaId] = useState(() => getSelectedEmpresaId(userId) ?? "");
  const [cpf, setCpf] = useState("");
  const [preview, setPreview] = useState<ReconcilePreview | null>(null);
  const [selectedClientId, setSelectedClientId] = useState("");
  const [reason, setReason] = useState("");
  const [acknowledged, setAcknowledged] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [attempted, setAttempted] = useState(false);
  const requestRef = useRef(0);
  const idempotencyRef = useRef<string | null>(null);
  const busyRef = useRef(false);
  const attemptRef = useRef<Parameters<typeof confirmAuthReconcile>[0] | null>(null);
  const allowed = active && isCLevel && !roleLoading;
  const actorRef = useRef(userId);
  actorRef.current = userId;
  const allowedRef = useRef(allowed);
  allowedRef.current = allowed;

  useEffect(() => {
    requestRef.current += 1;
    setPreview(null);
    setSelectedClientId("");
    setMessage(null);
    setReason("");
    setAcknowledged(false);
    setAttempted(false);
    idempotencyRef.current = null;
    attemptRef.current = null;
  }, [empresaId, cpf, userId, allowed]);

  useEffect(() => {
    if (!empresasLoading && !empresas.some((empresa) => empresa.id === empresaId)) {
      setEmpresaId(empresas[0]?.id ?? "");
    }
  }, [empresas, empresasLoading, empresaId]);

  const locate = async () => {
    if (busyRef.current || !allowed || !userId || empresasLoading) return;
    const normalized = normalizeCpf(cpf);
    if (!empresas.some((empresa) => empresa.id === empresaId) || !validCpf(normalized)) {
      setMessage("Selecione a empresa e informe um CPF válido.");
      return;
    }
    const actor = userId;
    const requestId = ++requestRef.current;
    setBusy(true);
    busyRef.current = true;
    setMessage(null);
    setPreview(null);
    setAttempted(false);
    setReason("");
    setAcknowledged(false);
    attemptRef.current = null;
    idempotencyRef.current = null;
    try {
      const result = await previewAuthReconcile(empresaId, normalized);
      if (requestId !== requestRef.current || actor !== actorRef.current || !allowedRef.current)
        return;
      const key = attemptKey();
      setPreview(result);
      setSelectedClientId("");
      idempotencyRef.current = key;
    } catch {
      if (requestId === requestRef.current) setMessage("Não foi possível localizar a identidade.");
    } finally {
      setBusy(false);
      busyRef.current = false;
    }
  };

  const confirm = async () => {
    if (busyRef.current || !allowed || !userId) return;
    if (
      !preview ||
      preview.empresaId !== empresaId ||
      !idempotencyRef.current ||
      !preview.candidates.some(
        (candidate) => candidate.clientId === selectedClientId && !candidate.blocked,
      ) ||
      !acknowledged ||
      !validReason(reason)
    ) {
      setMessage(
        "Escolha um cliente, confirme a declaração e informe uma justificativa de 15 a 500 caracteres.",
      );
      return;
    }
    setBusy(true);
    busyRef.current = true;
    setAttempted(true);
    setMessage(null);
    const actor = userId;
    const requestId = requestRef.current;
    attemptRef.current ??= {
      empresaId: preview.empresaId,
      userId: preview.userId,
      clientId: selectedClientId,
      expectedFingerprint: preview.fingerprint,
      reason,
      idempotencyKey: idempotencyRef.current,
    };
    try {
      const receipt = await confirmAuthReconcile(attemptRef.current);
      if (requestId !== requestRef.current || actor !== actorRef.current || !allowedRef.current)
        return;
      setPreview(null);
      setMessage(
        `Vínculo concluído para o cliente ${receipt.clientId}. Comando ${receipt.commandId}.`,
      );
      toast.success("Vínculo Auth ↔ CLIENT concluído.");
    } catch {
      if (requestId === requestRef.current && actor === actorRef.current && allowedRef.current)
        setMessage(
          "Não foi possível concluir o vínculo. Você pode tentar novamente com a mesma tentativa.",
        );
    } finally {
      setBusy(false);
      busyRef.current = false;
    }
  };

  if (roleLoading || empresasLoading)
    return <div className="p-6 text-sm text-muted-foreground">Validando autorização…</div>;
  if (!allowed)
    return (
      <Alert variant="destructive" className="m-6">
        <AlertDescription>
          Acesso restrito à diretoria ativa no EVA Flow, com autorização da empresa.
        </AlertDescription>
      </Alert>
    );

  return (
    <div className="space-y-6 p-6">
      <PageHeader
        eyebrow="MobiMedical"
        title="Reconciliar login ↔ cliente"
        description="Associe uma conta de login ao cliente CRM canônico após confirmação explícita."
      />
      <GlassCard className="space-y-4 p-5">
        <select
          disabled={busy}
          value={empresaId}
          onChange={(e) => setEmpresaId(e.target.value)}
          aria-label="Empresa"
          className="h-10 w-full rounded-md border bg-background px-3 text-sm"
        >
          <option value="">Selecione a empresa</option>
          {empresas.map((empresa) => (
            <option key={empresa.id} value={empresa.id}>
              {empresa.name}
            </option>
          ))}
        </select>
        <Input
          disabled={busy}
          value={cpf}
          onChange={(e) => setCpf(e.target.value)}
          placeholder="CPF"
          aria-label="CPF"
          inputMode="numeric"
        />
        <Button onClick={locate} disabled={busy}>
          {busy ? "Consultando…" : "Localizar"}
        </Button>
      </GlassCard>
      {message ? (
        <Alert>
          <AlertDescription>{message}</AlertDescription>
        </Alert>
      ) : null}
      {preview ? (
        <GlassCard className="space-y-4 p-5">
          <div className="text-sm">
            Conta: <span className="font-medium">{preview.displayName}</span> · CPF{" "}
            {preview.cpfMasked} · telefone {preview.phoneMasked ?? "não disponível"}
          </div>
          <div className="space-y-2">
            {preview.candidates.map((candidate) => (
              <label
                key={candidate.clientId}
                className="flex items-center gap-3 rounded border p-3 text-sm"
              >
                <input
                  type="radio"
                  name="client"
                  value={candidate.clientId}
                  checked={selectedClientId === candidate.clientId}
                  disabled={candidate.blocked || busy || attempted}
                  onChange={() => setSelectedClientId(candidate.clientId)}
                />
                <span>
                  {candidate.name} · {candidate.phoneMasked ?? "telefone não disponível"} ·{" "}
                  {candidate.status}
                  {candidate.blocked ? " · bloqueado" : ""}
                </span>
              </label>
            ))}
          </div>
          <Textarea
            aria-label="Justificativa"
            disabled={busy || attempted}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="Justificativa (15–500 caracteres)"
            maxLength={500}
          />
          <label className="flex items-start gap-2 text-sm">
            <Checkbox
              aria-label="Confirmo que a conta e o cliente são a mesma pessoa"
              disabled={busy || attempted}
              checked={acknowledged}
              onCheckedChange={(value) => setAcknowledged(value === true)}
            />
            <span>
              Confirmo que o login e o cliente são a mesma pessoa; este vínculo não concede consulta
              por si só.
            </span>
          </label>
          {preview.candidates.length === 0 ? (
            <p className="text-sm">Nenhum cliente encontrado. Nada foi alterado.</p>
          ) : null}
          {attempted ? (
            <p className="text-sm text-muted-foreground">
              Repetir conserva a mesma decisão e chave. Para alterar a decisão, use Localizar e gere
              uma nova prévia.
            </p>
          ) : null}
          <Button
            onClick={confirm}
            disabled={
              busy ||
              !acknowledged ||
              !validReason(reason) ||
              !preview.candidates.some(
                (candidate) => candidate.clientId === selectedClientId && !candidate.blocked,
              )
            }
          >
            Confirmar vínculo
          </Button>
        </GlassCard>
      ) : null}
    </div>
  );
}
