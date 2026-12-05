import { useMemo, useState } from "react";
import { GitBranch, Play, Plus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaWorkflowStudio } from "@/lib/eva/automation-governance";
import {
  buildShadowWorkflowSimulation,
  parseShadowWorkflowDefinition,
  summarizeShadowWorkflowDiff,
} from "@/lib/eva/workflow-shadow";

export default function WorkflowStudioV11Page() {
  const runtime = useEvaV11Runtime();
  const studio = useEvaWorkflowStudio(runtime.data?.empresaId);
  const studioData = studio.query.data;
  const [key, setKey] = useState("");
  const [name, setName] = useState("");
  const [definition, setDefinition] = useState('{"steps":[]}');
  const parsedDefinition = useMemo(() => parseShadowWorkflowDefinition(definition), [definition]);

  const versionsByWorkflow = useMemo(() => {
    const map = new Map<string, NonNullable<typeof studioData>["versions"]>();
    for (const version of studioData?.versions ?? []) {
      const current = map.get(version.workflow_id) ?? [];
      current.push(version);
      map.set(version.workflow_id, current);
    }
    return map;
  }, [studioData]);

  const priorDefinition = useMemo(() => {
    const current = (studioData?.workflows ?? []).find(
      (workflow) => workflow.workflow_key === key.trim(),
    );
    if (!current) return null;
    return (versionsByWorkflow.get(current.id) ?? [])[0]?.definition ?? null;
  }, [key, studioData, versionsByWorkflow]);

  const preview = useMemo(() => {
    if (!parsedDefinition.ok) return null;
    return {
      simulation: buildShadowWorkflowSimulation(parsedDefinition.definition),
      diff: summarizeShadowWorkflowDiff(priorDefinition, parsedDefinition.definition),
    };
  }, [parsedDefinition, priorDefinition]);

  const create = () => {
    if (!key.trim() || !name.trim() || !parsedDefinition.ok) return;
    studio.createVersion.mutate(
      { workflowKey: key.trim(), name: name.trim(), definition: parsedDefinition.definition },
      {
        onSuccess: () => {
          setKey("");
          setName("");
          setDefinition('{"steps":[]}');
        },
      },
    );
  };

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">Workflow Studio</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Versione, aprove e execute workflows sem destruir histórico. Toda versão publicada é
          imutável.
        </p>
      </div>

      <GlassCard className="space-y-3 p-5">
        <div className="grid gap-3 md:grid-cols-2">
          <Input
            value={key}
            onChange={(event) => setKey(event.target.value)}
            placeholder="workflow_key"
            aria-label="Chave do fluxo"
          />
          <Input
            value={name}
            onChange={(event) => setName(event.target.value)}
            placeholder="Nome do workflow"
            aria-label="Nome do fluxo"
          />
        </div>
        <Textarea
          value={definition}
          onChange={(event) => setDefinition(event.target.value)}
          aria-label="Definição do fluxo"
          className="min-h-32 font-mono text-xs"
        />
        <p
          className={parsedDefinition.ok ? "text-xs text-emerald-600" : "text-xs text-destructive"}
        >
          {parsedDefinition.ok
            ? "Definição válida para simulação SHADOW. Nenhum efeito externo será executado."
            : parsedDefinition.error}
        </p>
        {preview ? (
          <div className="grid gap-3 rounded-xl border border-border/70 bg-muted/20 p-3 md:grid-cols-2">
            <div>
              <p className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                Canvas Shadow
              </p>
              <div className="mt-2 flex flex-wrap gap-2">
                {preview.simulation.steps.map((step) => (
                  <span
                    key={step.id}
                    className="rounded-full border border-border bg-background px-2 py-1 text-xs"
                  >
                    {step.order}. {step.label || step.id} · {step.kind}
                  </span>
                ))}
              </div>
            </div>
            <div>
              <p className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                Diff da versão
              </p>
              <p className="mt-2 text-xs text-muted-foreground">
                +{preview.diff.added.length} adicionados · ~{preview.diff.changed.length} alterados
                · -{preview.diff.removed.length} removidos · efeitos externos: não
              </p>
            </div>
          </div>
        ) : null}
        <div className="flex justify-end">
          <Button
            onClick={create}
            disabled={studio.createVersion.isPending || !key || !name || !parsedDefinition.ok}
          >
            <Plus className="mr-2 size-4" /> Criar nova versão
          </Button>
        </div>
      </GlassCard>

      <div className="space-y-4">
        {(studio.query.data?.workflows ?? []).map((workflow) => (
          <GlassCard key={workflow.id} className="overflow-hidden p-0">
            <div className="flex flex-wrap items-start justify-between gap-3 border-b border-border/70 px-5 py-4">
              <div className="flex gap-3">
                <GitBranch className="mt-1 size-5 text-primary" />
                <div>
                  <p className="font-semibold">{workflow.name}</p>
                  <p className="text-xs text-muted-foreground">{workflow.workflow_key}</p>
                </div>
              </div>
              <StatusBadge tone={workflow.status === "ACTIVE" ? "success" : "info"}>
                {workflow.status}
              </StatusBadge>
            </div>
            <div className="divide-y divide-border/60">
              {(versionsByWorkflow.get(workflow.id) ?? []).map((version) => (
                <div key={version.id} className="px-5 py-4">
                  <div className="flex flex-wrap items-center justify-between gap-3">
                    <div>
                      <p className="text-sm font-medium">Versão {version.version}</p>
                      <p className="text-xs text-muted-foreground">
                        {version.content_hash.slice(0, 14)}… · hops {version.max_hops} · retries{" "}
                        {version.max_retries}
                      </p>
                    </div>
                    <StatusBadge tone={version.lifecycle_status === "ACTIVE" ? "success" : "info"}>
                      {version.lifecycle_status}
                    </StatusBadge>
                  </div>
                  <div className="mt-3 flex flex-wrap gap-2">
                    {["TESTED", "APPROVED", "SHADOW", "RETIRED"].map((status) => (
                      <Button
                        key={status}
                        size="sm"
                        variant="outline"
                        onClick={() =>
                          studio.publish.mutate({
                            versionId: version.id,
                            status,
                            reason: `Workflow ${workflow.workflow_key} → ${status}`,
                          })
                        }
                        disabled={studio.publish.isPending || version.lifecycle_status === status}
                      >
                        {status}
                      </Button>
                    ))}
                    <Button
                      size="sm"
                      onClick={() => studio.run.mutate({ versionId: version.id, mode: "SHADOW" })}
                      disabled={studio.run.isPending}
                    >
                      <Play className="mr-2 size-3.5" /> Shadow
                    </Button>
                  </div>
                </div>
              ))}
            </div>
          </GlassCard>
        ))}
      </div>

      <GlassCard className="p-5">
        <p className="text-sm font-semibold">Trace de execuções</p>
        <p className="mt-1 text-xs text-muted-foreground">
          Somente recibos do registry. Uma execução Shadow não altera o runtime legado.
        </p>
        <div className="mt-3 space-y-2">
          {(studio.query.data?.runs ?? []).slice(0, 10).map((run) => (
            <div
              key={run.id}
              className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-border/70 p-3 text-xs"
            >
              <span>
                {run.mode} · {run.status}
              </span>
              <span className="text-muted-foreground">
                efeitos externos: {run.external_effects ? "sim" : "não"}
              </span>
            </div>
          ))}
          {(studio.query.data?.runs ?? []).length === 0 ? (
            <p className="text-xs text-muted-foreground">
              Nenhum trace registrado para esta operação.
            </p>
          ) : null}
        </div>
      </GlassCard>

      <GlassCard className="p-5 text-sm text-muted-foreground">
        Esta tela está limitada aos estados rascunho, testado, aprovado, sombra e aposentado. Teste
        controlado e ativo exigem uma versão de promoção separada, política, comando e aprovação
        humana.
      </GlassCard>
    </div>
  );
}
