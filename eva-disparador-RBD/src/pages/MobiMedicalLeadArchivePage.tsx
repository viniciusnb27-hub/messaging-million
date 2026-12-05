import { useState } from "react";
import { Archive, CheckCircle2, LoaderCircle, RefreshCw, ShieldCheck } from "lucide-react";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { useUserRole } from "@/hooks/useUserRole";
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import {
  isMobiMedicalArchiveConfirmationReady,
  parseMobiMedicalLeadArchivePreview,
  parseMobiMedicalLeadArchiveReceipt,
  safeMobiMedicalArchiveError,
  type MobiMedicalLeadArchivePreview,
  type MobiMedicalLeadArchiveReceipt,
} from "@/lib/eva/mobimedical-crm-archive";

const countFormat = new Intl.NumberFormat("pt-BR");

type PreviewSnapshot = {
  actorUserId: string;
  idempotencyKey: string;
  value: MobiMedicalLeadArchivePreview;
};

export default function MobiMedicalLeadArchivePage() {
  const { isCLevel, active, loading: roleLoading } = useUserRole();
  const [previewSnapshot, setPreviewSnapshot] = useState<PreviewSnapshot | null>(null);
  const [typedLeadCount, setTypedLeadCount] = useState("");
  const [typedFingerprint, setTypedFingerprint] = useState("");
  const [reason, setReason] = useState("");
  const [acknowledged, setAcknowledged] = useState(false);
  const [previewing, setPreviewing] = useState(false);
  const [archiving, setArchiving] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [receipt, setReceipt] = useState<MobiMedicalLeadArchiveReceipt | null>(null);

  const preview = previewSnapshot?.value ?? null;
  const canArchive = isMobiMedicalArchiveConfirmationReady({
    preview,
    typedLeadCount,
    typedFingerprint,
    reason,
    acknowledged,
  });

  async function createPreview() {
    if (previewing || archiving || !isCLevel || !active) return;
    setPreviewing(true);
    setError(null);
    setReceipt(null);
    setPreviewSnapshot(null);
    setTypedLeadCount("");
    setTypedFingerprint("");
    setReason("");
    setAcknowledged(false);
    try {
      const {
        data: { user },
        error: identityError,
      } = await supabase.auth.getUser();
      if (identityError || !user?.id) throw new Error("crm_lead_archive_c_level_actor_required");

      const result = await evaRpc("eva_crm_mobimedical_lead_archive_preview", {
        p_actor_user_id: user.id,
      });
      if (result.error) throw result.error;
      const value = parseMobiMedicalLeadArchivePreview(result.data);
      if (!value) throw new Error("crm_lead_archive_invalid_preview_response");
      setPreviewSnapshot({
        actorUserId: user.id,
        idempotencyKey: crypto.randomUUID(),
        value,
      });
    } catch (caught: unknown) {
      setError(safeMobiMedicalArchiveError(caught));
    } finally {
      setPreviewing(false);
    }
  }

  async function archivePreviewedBatch() {
    if (!previewSnapshot || !canArchive || archiving || !isCLevel || !active) return;
    setArchiving(true);
    setError(null);
    try {
      const {
        data: { user },
        error: identityError,
      } = await supabase.auth.getUser();
      if (identityError || !user?.id || user.id !== previewSnapshot.actorUserId) {
        throw new Error("crm_lead_archive_c_level_actor_required");
      }

      const result = await evaRpc("eva_crm_mobimedical_lead_archive_for_actor", {
        p_actor_user_id: user.id,
        p_expected_lead_count: previewSnapshot.value.eligibleLeadCount,
        p_expected_fingerprint_sha256: previewSnapshot.value.fingerprintSha256,
        p_idempotency_key: previewSnapshot.idempotencyKey,
        p_reason: reason.trim(),
      });
      if (result.error) throw result.error;
      const value = parseMobiMedicalLeadArchiveReceipt(result.data);
      if (
        !value ||
        value.archivedLeadCount !== previewSnapshot.value.eligibleLeadCount ||
        value.fingerprintSha256 !== previewSnapshot.value.fingerprintSha256
      ) {
        throw new Error("crm_lead_archive_invalid_receipt");
      }
      setReceipt(value);
      setPreviewSnapshot(null);
      setTypedLeadCount("");
      setTypedFingerprint("");
      setReason("");
      setAcknowledged(false);
    } catch (caught: unknown) {
      setError(safeMobiMedicalArchiveError(caught));
    } finally {
      setArchiving(false);
    }
  }

  if (roleLoading) {
    return (
      <div className="flex min-h-48 items-center justify-center" role="status" aria-live="polite">
        <LoaderCircle className="mr-2 h-5 w-5 animate-spin" />
        Confirmando acesso…
      </div>
    );
  }

  if (!active || !isCLevel) {
    return (
      <Card className="mx-auto max-w-2xl">
        <CardHeader>
          <CardTitle>Acesso restrito</CardTitle>
          <CardDescription>
            Esta operação está disponível apenas para a diretoria autorizada no EVA Flow.
          </CardDescription>
        </CardHeader>
      </Card>
    );
  }

  return (
    <main className="mx-auto max-w-4xl space-y-6">
      <header className="space-y-2">
        <div className="flex items-center gap-2 text-primary">
          <Archive className="h-5 w-5" aria-hidden="true" />
          <span className="text-sm font-medium">MobiMedical · EVA Flow</span>
        </div>
        <h1 className="text-2xl font-semibold tracking-tight">Reinício seguro do CRM</h1>
        <p className="max-w-3xl text-sm text-muted-foreground">
          A prévia mostra somente a quantidade e a impressão digital do lote. Nada é alterado até
          confirmar a mesma quantidade e SHA-256. O comando é reversível e não envia dados a
          serviços externos.
        </p>
      </header>

      <Alert>
        <ShieldCheck className="h-4 w-4" aria-hidden="true" />
        <AlertTitle>Escopo protegido</AlertTitle>
        <AlertDescription>
          Apenas leads elegíveis e sem vínculos protegidos da MobiMedical podem ser arquivados.
          Pacientes, prontuários/consultas, financeiro, autenticação, preferências de contato e
          auditoria/histórico existentes são preservados.
        </AlertDescription>
      </Alert>

      <Card>
        <CardHeader>
          <CardTitle>1. Conferir prévia</CardTitle>
          <CardDescription>
            A consulta é somente leitura. Gere uma prévia nova imediatamente antes de decidir.
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <Button
            type="button"
            onClick={() => void createPreview()}
            disabled={previewing || archiving}
          >
            {previewing ? (
              <LoaderCircle className="h-4 w-4 animate-spin" aria-hidden="true" />
            ) : (
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
            )}
            {previewing ? "Gerando prévia…" : "Gerar prévia segura"}
          </Button>

          {preview ? (
            <dl className="grid gap-4 rounded-lg border bg-muted/20 p-4 sm:grid-cols-2">
              <div>
                <dt className="text-sm text-muted-foreground">Empresa</dt>
                <dd className="font-medium">{preview.company}</dd>
              </div>
              <div>
                <dt className="text-sm text-muted-foreground">Leads elegíveis</dt>
                <dd className="text-xl font-semibold">
                  {countFormat.format(preview.eligibleLeadCount)}
                </dd>
              </div>
              <div className="sm:col-span-2">
                <dt className="text-sm text-muted-foreground">Fingerprint SHA-256 do lote</dt>
                <dd className="mt-1 break-all font-mono text-xs" data-testid="archive-fingerprint">
                  {preview.fingerprintSha256}
                </dd>
              </div>
              <div className="sm:col-span-2 flex flex-wrap gap-x-5 gap-y-1 text-xs text-muted-foreground">
                <span>Modo: {preview.mode}</span>
                <span>Reversível: sim</span>
                <span>Efeitos externos: não</span>
              </div>
            </dl>
          ) : null}
        </CardContent>
      </Card>

      {preview && preview.eligibleLeadCount > 0 ? (
        <Card>
          <CardHeader>
            <CardTitle>2. Confirmar lote exato</CardTitle>
            <CardDescription>
              Digite os valores exibidos acima e registre o motivo. A operação é bloqueada se a
              contagem ou fingerprint da base mudar.
            </CardDescription>
          </CardHeader>
          <CardContent className="space-y-4">
            {preview.eligibleLeadCount > 10_000 ? (
              <Alert variant="destructive">
                <AlertTitle>Lote acima do limite operacional</AlertTitle>
                <AlertDescription>
                  O comando aceita até 10.000 registros por lote. Nenhum arquivamento será
                  habilitado para esta prévia.
                </AlertDescription>
              </Alert>
            ) : null}
            <div className="grid gap-4 sm:grid-cols-2">
              <div className="space-y-2">
                <Label htmlFor="archive-lead-count">Digite a quantidade exata</Label>
                <Input
                  id="archive-lead-count"
                  inputMode="numeric"
                  autoComplete="off"
                  value={typedLeadCount}
                  onChange={(event) => setTypedLeadCount(event.target.value)}
                  aria-describedby="archive-count-help"
                  disabled={archiving}
                />
                <p id="archive-count-help" className="text-xs text-muted-foreground">
                  Esperado: {countFormat.format(preview.eligibleLeadCount)}
                </p>
              </div>
              <div className="space-y-2">
                <Label htmlFor="archive-fingerprint">Cole o SHA-256 exato</Label>
                <Input
                  id="archive-fingerprint"
                  autoComplete="off"
                  autoCapitalize="off"
                  spellCheck={false}
                  value={typedFingerprint}
                  onChange={(event) => setTypedFingerprint(event.target.value)}
                  disabled={archiving}
                />
              </div>
            </div>
            <div className="space-y-2">
              <Label htmlFor="archive-reason">Motivo (8 a 240 caracteres)</Label>
              <Textarea
                id="archive-reason"
                value={reason}
                maxLength={240}
                onChange={(event) => setReason(event.target.value)}
                placeholder="Descreva por que este lote está sendo arquivado."
                disabled={archiving}
              />
            </div>
            <div className="flex items-start gap-3 rounded-lg border p-3">
              <Checkbox
                id="archive-acknowledge"
                checked={acknowledged}
                onCheckedChange={(checked) => setAcknowledged(checked === true)}
                disabled={archiving}
              />
              <Label htmlFor="archive-acknowledge" className="cursor-pointer leading-5">
                Confirmo que revisei a quantidade e o fingerprint deste lote da MobiMedical e
                autorizo arquivar somente este lote reversível.
              </Label>
            </div>
            <Button
              type="button"
              variant="destructive"
              onClick={() => void archivePreviewedBatch()}
              disabled={!canArchive || previewing || archiving}
            >
              {archiving ? (
                <LoaderCircle className="h-4 w-4 animate-spin" aria-hidden="true" />
              ) : (
                <Archive className="h-4 w-4" aria-hidden="true" />
              )}
              {archiving ? "Arquivando lote…" : "Arquivar somente o lote confirmado"}
            </Button>
          </CardContent>
        </Card>
      ) : null}

      {preview?.eligibleLeadCount === 0 ? (
        <Alert>
          <CheckCircle2 className="h-4 w-4" aria-hidden="true" />
          <AlertTitle>Nenhum lead elegível</AlertTitle>
          <AlertDescription>Não há nada para arquivar nesta prévia.</AlertDescription>
        </Alert>
      ) : null}

      {error ? (
        <Alert variant="destructive">
          <AlertTitle>Não foi possível continuar</AlertTitle>
          <AlertDescription>{error}</AlertDescription>
        </Alert>
      ) : null}

      {receipt ? (
        <Alert>
          <CheckCircle2 className="h-4 w-4" aria-hidden="true" />
          <AlertTitle>Comando concluído</AlertTitle>
          <AlertDescription>
            {countFormat.format(receipt.archivedLeadCount)} leads foram arquivados de forma
            reversível. Identificador do comando:{" "}
            <span className="font-mono">{receipt.commandId}</span>.
            {receipt.replayed ? " Esta é a confirmação do mesmo comando idempotente." : ""}
          </AlertDescription>
        </Alert>
      ) : null}
    </main>
  );
}
