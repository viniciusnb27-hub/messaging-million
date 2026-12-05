import { useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useAuth } from "@/hooks/useAuth";
import { evaRpc, type EvaRpcResult } from "@/integrations/supabase/rpc";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";

type Terms = { version: string | null; documentUrl: string | null; externalEffects: false };
function ensureTerms({ data, error }: EvaRpcResult<unknown>): Terms {
  const terms = data as Terms | null;
  if (error || !terms || terms.externalEffects !== false) throw new Error("terms_unavailable");
  return terms;
}

export function NativePatientTermsConfig({
  empresaId,
  productId,
}: {
  empresaId: string;
  productId: string;
}) {
  const { user } = useAuth();
  // Remount when company/product/account changes: no stale draft can cross scope.
  return (
    <TermsForm
      key={`${user?.id}:${empresaId}:${productId}`}
      empresaId={empresaId}
      productId={productId}
      userId={user?.id}
    />
  );
}

function TermsForm({
  empresaId,
  productId,
  userId,
}: {
  empresaId: string;
  productId: string;
  userId?: string;
}) {
  const [version, setVersion] = useState("");
  const [url, setUrl] = useState("");
  const [reason, setReason] = useState("");
  const [approved, setApproved] = useState(false);
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState("");
  const attempt = useRef<{ payload: string; key: string } | null>(null);
  const query = useQuery({
    queryKey: ["clinic-native-terms", userId, empresaId, productId],
    enabled: Boolean(userId),
    retry: false,
    queryFn: async () =>
      ensureTerms(
        await evaRpc("eva_clinic_native_terms_get", {
          p_empresa_id: empresaId,
          p_product_id: productId,
        }),
      ),
  });
  const valid =
    version.trim().length > 0 &&
    /^https:\/\/[A-Za-z0-9][A-Za-z0-9.-]*(\/[^\s?#]*)?$/.test(url.trim()) &&
    reason.trim().length >= 5;
  async function save() {
    if (!approved || !valid || busy || !query.data) return;
    const payload = JSON.stringify([version.trim(), url.trim(), reason.trim()]);
    if (attempt.current?.payload !== payload)
      attempt.current = { payload, key: crypto.randomUUID() };
    setBusy(true);
    setStatus("");
    try {
      ensureTerms(
        await evaRpc("eva_clinic_native_terms_configure", {
          p_empresa_id: empresaId,
          p_product_id: productId,
          p_version: version.trim(),
          p_document_url: url.trim(),
          p_reason: reason.trim(),
          p_idempotency_key: attempt.current.key,
        }),
      );
      setStatus("Termos configurados. Nenhum paciente, cobrança ou envio foi criado.");
      setApproved(false);
      await query.refetch();
    } catch {
      setStatus(
        "Não foi possível confirmar a configuração. Confira os dados e tente novamente; a mesma tentativa não será duplicada.",
      );
    } finally {
      setBusy(false);
    }
  }
  return (
    <GlassCard className="space-y-3 p-5">
      <h2 className="font-semibold">Termos do cadastro nativo</h2>
      <p className="text-sm text-muted-foreground">
        Informe uma versão e o endereço HTTPS do documento já aprovado. Esta configuração não aprova
        juridicamente o conteúdo, não publica arquivos e não habilita efeitos clínicos ou
        financeiros.
      </p>
      {query.isError ? (
        <p role="alert">Configuração indisponível ou acesso ao EVA Flow não autorizado.</p>
      ) : query.data ? (
        <p className="text-sm">Versão atual: {query.data.version ?? "Pendente"}</p>
      ) : (
        <p>Carregando termos…</p>
      )}
      <label className="block text-sm">
        Versão aprovada
        <Input
          aria-label="Versão aprovada"
          maxLength={120}
          value={version}
          disabled={busy}
          onChange={(e) => setVersion(e.target.value)}
        />
      </label>
      <label className="block text-sm">
        Documento aprovado (HTTPS)
        <Input
          aria-label="Documento aprovado (HTTPS)"
          type="url"
          maxLength={2048}
          value={url}
          disabled={busy}
          onChange={(e) => setUrl(e.target.value)}
        />
      </label>
      <label className="block text-sm">
        Motivo da configuração
        <Input
          aria-label="Motivo da configuração"
          maxLength={500}
          value={reason}
          disabled={busy}
          onChange={(e) => setReason(e.target.value)}
        />
      </label>
      <label className="flex gap-2 text-sm">
        <input
          type="checkbox"
          checked={approved}
          disabled={busy}
          onChange={(e) => setApproved(e.target.checked)}
        />
        Confirmo que esta versão e este documento foram aprovados para o cadastro.
      </label>
      <Button
        disabled={!query.data || query.isError || !approved || !valid || busy}
        onClick={() => void save()}
      >
        {busy ? "Salvando…" : "Salvar termos aprovados"}
      </Button>
      {status ? (
        <p role="status" className="text-sm">
          {status}
        </p>
      ) : null}
    </GlassCard>
  );
}
