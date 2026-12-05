import { BadgeCheck, LockKeyhole, ShieldCheck, SlidersHorizontal } from "lucide-react";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";

export default function FinanceControlV11Page() {
  const runtime = useEvaV11Runtime();

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (runtime.isError) {
    return (
      <V11ReadModelError
        message={runtime.error instanceof Error ? runtime.error.message : undefined}
        onRetry={() => void runtime.refetch()}
      />
    );
  }

  const context = runtime.data;
  if (!context) return null;
  const financeCapabilities = context.capabilities.filter((capability) =>
    capability.startsWith("finance."),
  );
  const activeFlags = Object.entries(context.featureFlags).filter(([, enabled]) => enabled);

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Controle"
        description="Permissões e estados internos da sessão atual, sem expor credenciais ou configurações sensíveis."
        meta={[
          { label: "Empresa", value: context.empresaId.slice(0, 8), tone: "info" },
          {
            label: "Sessão",
            value: context.degraded ? "Modo restrito" : "Ativa",
            tone: context.degraded ? "warning" : "success",
          },
        ]}
      />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Capacidades financeiras"
          value={String(financeCapabilities.length)}
          helper="Permissões efetivas desta sessão."
          icon={ShieldCheck}
          tone="success"
        />
        <MetricCard
          label="Unidades autorizadas"
          value={String(context.businessUnitIds.length)}
          helper="Escopo econômico disponível."
          icon={BadgeCheck}
          tone="neutral"
        />
        <MetricCard
          label="Sinais ativos"
          value={String(activeFlags.length)}
          helper="Estados habilitados para este perfil."
          icon={SlidersHorizontal}
          tone="info"
        />
        <MetricCard
          label="Acesso protegido"
          value={context.degraded ? "Restrito" : "Verificado"}
          helper="A EVA consulta a política do servidor."
          icon={LockKeyhole}
          tone={context.degraded ? "warning" : "success"}
        />
      </section>

      <section className="grid gap-6 xl:grid-cols-2">
        <GlassCard className="p-5 sm:p-6">
          <div className="flex items-center justify-between gap-4">
            <div>
              <h2 className="font-semibold">Permissões financeiras</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                O banco continua sendo a autoridade para leitura e escrita.
              </p>
            </div>
            <StatusBadge tone="success">Sessão atual</StatusBadge>
          </div>
          <div className="mt-5 flex flex-wrap gap-2">
            {financeCapabilities.length ? (
              financeCapabilities.map((capability) => (
                <StatusBadge key={capability} tone="neutral">
                  {capability}
                </StatusBadge>
              ))
            ) : (
              <p className="text-sm text-muted-foreground">
                Nenhuma capacidade financeira foi concedida a este perfil.
              </p>
            )}
          </div>
        </GlassCard>

        <GlassCard className="p-5 sm:p-6">
          <div>
            <h2 className="font-semibold">Estados da sessão</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Estados de funcionalidade recebidos do contexto V11.
            </p>
          </div>
          <div className="mt-5 flex flex-wrap gap-2">
            {activeFlags.length ? (
              activeFlags.map(([flag]) => (
                <StatusBadge key={flag} tone="info">
                  {flag}
                </StatusBadge>
              ))
            ) : (
              <p className="text-sm text-muted-foreground">
                Nenhum estado adicional está ativo para esta sessão.
              </p>
            )}
          </div>
        </GlassCard>
      </section>

      <SurfaceHint
        title="Controle de efeitos"
        description="Esta área é somente de leitura. Credenciais, chamadas a fornecedores e ações financeiras externas não são expostas nem acionadas pela interface."
      />
    </div>
  );
}
