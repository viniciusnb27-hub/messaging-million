import { useState } from "react";
import { AlertTriangle, ShieldAlert } from "lucide-react";
import { useMutation } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader, SurfaceHint } from "@/components/eva";
import { OperatingWorkspacePage } from "@/components/eva/OperatingWorkspacePage";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { createRpcCaller } from "@/lib/eva/rpc";
import { describeError } from "@/lib/eva/conversation-errors";

const rpc = createRpcCaller("eva_rpc_failed");

export default function SecurityControlV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const [title, setTitle] = useState("");
  const [severity, setSeverity] = useState("SEV2");
  const [status, setStatus] = useState("OPEN");
  const [scope, setScope] = useState("");
  const [reason, setReason] = useState("");

  const incident = useMutation({
    mutationFn: () => {
      if (!empresaId || !title.trim()) throw new Error("Título obrigatório.");
      return rpc("eva_incident_upsert", {
        p_empresa_id: empresaId,
        p_product_id: null,
        p_severity: severity,
        p_title: title.trim(),
        p_status: status,
        p_owner: null,
        p_metadata: { source: "SECURITY_COCKPIT" },
        p_id: null,
      });
    },
  });

  const hold = useMutation({
    mutationFn: (active: boolean) => {
      if (!empresaId || !scope.trim() || !reason.trim())
        throw new Error("Escopo e motivo são obrigatórios.");
      return rpc("eva_legal_hold_set", {
        p_empresa_id: empresaId,
        p_scope_type: "MANUAL",
        p_scope_key: scope.trim(),
        p_reason: reason.trim(),
        p_active: active,
      });
    },
  });

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Governança"
        title="Segurança"
        description="Registro de incidentes e preservação de evidências, com histórico auditável e acesso restrito."
      />
      <div className="grid gap-5 xl:grid-cols-2">
        <GlassCard className="space-y-4 p-5">
          <div className="flex items-center gap-2">
            <ShieldAlert className="size-5 text-primary" />
            <h2 className="font-semibold">Incidente</h2>
          </div>
          <Input
            value={title}
            onChange={(event) => setTitle(event.target.value)}
            placeholder="Título do incidente"
            aria-label="Título do incidente"
          />
          <div className="grid grid-cols-2 gap-3">
            <Input
              value={severity}
              onChange={(event) => setSeverity(event.target.value.toUpperCase())}
              placeholder="SEV0..SEV3"
              aria-label="Gravidade (SEV0 a SEV3)"
            />
            <Input
              value={status}
              onChange={(event) => setStatus(event.target.value.toUpperCase())}
              placeholder="OPEN / CONTAINED..."
              aria-label="Estado do incidente"
            />
          </div>
          <Button onClick={() => incident.mutate()} disabled={incident.isPending || !title.trim()}>
            <AlertTriangle className="mr-2 size-4" />
            Registrar incidente
          </Button>
          {incident.error ? (
            <p className="text-sm text-destructive">
              {describeError(incident.error, "Não foi possível concluir.")}
            </p>
          ) : null}
        </GlassCard>

        <GlassCard className="space-y-4 p-5">
          <h2 className="font-semibold">Preservação de evidência</h2>
          <Input
            value={scope}
            onChange={(event) => setScope(event.target.value)}
            placeholder="Escopo ou identificador"
            aria-label="Escopo ou identificador da evidência"
          />
          <Textarea
            value={reason}
            onChange={(event) => setReason(event.target.value)}
            placeholder="Motivo"
            aria-label="Motivo da preservação"
          />
          <div className="flex gap-2">
            <Button onClick={() => hold.mutate(true)} disabled={hold.isPending}>
              Preservar evidência
            </Button>
            <Button variant="outline" onClick={() => hold.mutate(false)} disabled={hold.isPending}>
              Liberar evidência
            </Button>
          </div>
          {hold.error ? (
            <p className="text-sm text-destructive">
              {describeError(hold.error, "Não foi possível concluir.")}
            </p>
          ) : null}
        </GlassCard>
      </div>
      <SurfaceHint
        title="Operação por exceção"
        description="Esta área prioriza incidentes, riscos e ações; configurações sensíveis ficam protegidas no servidor e não aparecem em texto puro."
      />
      <OperatingWorkspacePage
        config={{
          workspace: "governance.security",
          title: "Evidências e ações de segurança",
          description: "Ocorrências, ações, prazos e histórico.",
          createCommandType: "governance.security-finding.upsert",
          aggregateType: "security.finding",
          createLabel: "Nova ocorrência",
          supportsDueDate: true,
        }}
      />
    </div>
  );
}
