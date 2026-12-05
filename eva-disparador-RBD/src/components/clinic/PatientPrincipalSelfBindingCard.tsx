import { useRef, useState } from "react";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Textarea } from "@/components/ui/textarea";
import { evaRpc, type EvaRpcResult } from "@/integrations/supabase/rpc";

type SelfPreview =
  | { available: false; externalEffects: false }
  | {
      available: true;
      maskedPhoneSuffix: string;
      reviewedExpiredRegistrationCount: number;
      fingerprint: string;
      externalEffects: false;
    };

function unwrap({ data, error }: EvaRpcResult<unknown>): unknown {
  if (error) throw new Error("rpc_failed");
  return data;
}

function parseSelfPreview(value: unknown): SelfPreview {
  if (!value || typeof value !== "object") throw new Error("preview_unavailable");
  const result = value as Record<string, unknown>;
  if (result.available === false && result.externalEffects === false) {
    return { available: false, externalEffects: false };
  }
  if (
    result.available !== true ||
    typeof result.maskedPhoneSuffix !== "string" ||
    !/^\*{3,6}\d{4}$/.test(result.maskedPhoneSuffix) ||
    typeof result.reviewedExpiredRegistrationCount !== "number" ||
    !Number.isInteger(result.reviewedExpiredRegistrationCount) ||
    result.reviewedExpiredRegistrationCount < 0 ||
    typeof result.fingerprint !== "string" ||
    !/^[0-9a-f]{64}$/.test(result.fingerprint) ||
    result.externalEffects !== false
  ) {
    throw new Error("preview_unavailable");
  }
  return result as unknown as SelfPreview;
}

/**
 * Self-scoped API contract expected by this card:
 * `eva_patient_principal_self_preview(p_empresa)` returns only availability, a masked phone
 * suffix, reviewed expired-registration count, a fingerprint when available, and
 * `externalEffects: false`.
 * `eva_patient_principal_self_confirm` requires the expected fingerprint,
 * `p_same_person_confirmed: true`, a reason and explicit self-approval reason, an idempotency
 * UUID, and returns `PENDING` only.
 * The existing raw-ID preview/confirm RPCs are intentionally never called here.
 */
export function PatientPrincipalSelfBindingCard({ empresaId }: { empresaId: string }) {
  const [preview, setPreview] = useState<SelfPreview | null>(null);
  const [samePerson, setSamePerson] = useState(false);
  const [approved, setApproved] = useState(false);
  const [reason, setReason] = useState("");
  const [selfApprovalReason, setSelfApprovalReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [done, setDone] = useState(false);
  const confirmationAttempt = useRef<{ payload: string; idempotencyKey: string } | null>(null);

  const validReasons = reason.trim().length >= 15 && selfApprovalReason.trim().length >= 15;

  async function loadPreview() {
    if (!empresaId || busy) return;
    setBusy(true);
    setError("");
    setPreview(null);
    setDone(false);
    setSamePerson(false);
    setApproved(false);
    try {
      // This self-scoped endpoint must derive the signed-in owner's identities on the server.
      const result = parseSelfPreview(
        unwrap(await evaRpc("eva_patient_principal_self_preview", { p_empresa: empresaId })),
      );
      setPreview(result);
      if (!result.available) setError("Não há uma associação própria disponível para revisão.");
    } catch {
      setError("Não foi possível preparar a revisão própria. A associação não foi alterada.");
    } finally {
      setBusy(false);
    }
  }

  async function confirmSelfBinding() {
    if (!preview?.available || !samePerson || !approved || !validReasons || busy || done) return;
    setBusy(true);
    setError("");
    try {
      const payload = JSON.stringify([
        empresaId,
        preview.fingerprint,
        reason.trim(),
        selfApprovalReason.trim(),
      ]);
      if (confirmationAttempt.current?.payload !== payload) {
        confirmationAttempt.current = { payload, idempotencyKey: crypto.randomUUID() };
      }
      const result = unwrap(
        await evaRpc("eva_patient_principal_self_confirm", {
          p_empresa: empresaId,
          p_expected_fingerprint: preview.fingerprint,
          p_same_person_confirmed: true,
          p_reason: reason.trim(),
          p_self_approval_reason: selfApprovalReason.trim(),
          p_idempotency_key: confirmationAttempt.current.idempotencyKey,
        }),
      );
      if (
        !result ||
        typeof result !== "object" ||
        (result as { status?: unknown }).status !== "PENDING" ||
        (result as { externalEffects?: unknown }).externalEffects !== false
      ) {
        throw new Error("unexpected_confirmation_result");
      }
      setDone(true);
    } catch {
      setError(
        "Não foi possível confirmar. Nenhuma confirmação concluída foi reconhecida; revise e tente novamente.",
      );
    } finally {
      setBusy(false);
    }
  }

  return (
    <GlassCard className="space-y-4 p-5">
      <div>
        <h2 className="font-semibold">Revisar minha identidade de paciente</h2>
        <p className="mt-1 text-sm text-muted-foreground">
          Esta revisão permite solicitar a associação da sua identidade canônica a um principal de
          paciente separado. A confirmação cria somente um vínculo pendente. A verificação posterior
          por código no telefone será necessária para concluir o acesso; nenhum código será enviado
          por esta etapa.
        </p>
      </div>

      <Button
        type="button"
        variant="outline"
        disabled={!empresaId || busy || done}
        onClick={() => void loadPreview()}
      >
        {busy && !preview ? "Preparando revisão…" : "Revisar minha associação"}
      </Button>

      {busy ? <p role="status">Processando a revisão…</p> : null}
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}

      {preview?.available ? (
        <div className="space-y-4" aria-label="Detalhes da revisão própria">
          <dl className="grid gap-3 text-sm sm:grid-cols-2">
            <div>
              <dt className="text-muted-foreground">Telefone cadastrado</dt>
              <dd>{preview.maskedPhoneSuffix}</dd>
            </div>
            <div>
              <dt className="text-muted-foreground">Cadastros expirados revisados</dt>
              <dd>{preview.reviewedExpiredRegistrationCount} registro(s)</dd>
            </div>
          </dl>

          <label className="flex items-start gap-3 text-sm">
            <Checkbox
              checked={samePerson}
              disabled={busy || done}
              onCheckedChange={(value) => setSamePerson(value === true)}
            />
            <span>
              Confirmo que a identidade canônica reconhecida pelo serviço é minha e que esta
              solicitação deve criar um principal de paciente separado para mim.
            </span>
          </label>

          <label className="block space-y-1 text-sm">
            <span>Motivo da revisão (mínimo de 15 caracteres)</span>
            <Textarea
              aria-label="Motivo da revisão"
              maxLength={500}
              value={reason}
              disabled={busy || done}
              onChange={(event) => setReason(event.target.value)}
            />
          </label>

          <label className="block space-y-1 text-sm">
            <span>Motivo da minha aprovação explícita (mínimo de 15 caracteres)</span>
            <Textarea
              aria-label="Motivo da minha aprovação explícita"
              maxLength={500}
              value={selfApprovalReason}
              disabled={busy || done}
              onChange={(event) => setSelfApprovalReason(event.target.value)}
            />
          </label>

          <label className="flex items-start gap-3 text-sm">
            <Checkbox
              checked={approved}
              disabled={busy || done}
              onCheckedChange={(value) => setApproved(value === true)}
            />
            <span>
              Autorizo somente a criação de uma solicitação pendente de vínculo em meu próprio nome.
            </span>
          </label>

          <Button
            type="button"
            disabled={!samePerson || !approved || !validReasons || busy || done}
            onClick={() => void confirmSelfBinding()}
          >
            {busy ? "Confirmando…" : "Solicitar vínculo pendente"}
          </Button>
        </div>
      ) : null}

      {done ? (
        <p role="status" className="text-sm">
          Solicitação pendente criada. O vínculo ainda não está ativo; a confirmação posterior do
          telefone por código será necessária. Nenhum OTP foi enviado e nenhum papel de usuário foi
          alterado.
        </p>
      ) : null}
    </GlassCard>
  );
}
