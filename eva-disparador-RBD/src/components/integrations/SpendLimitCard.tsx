import { useState } from "react";
import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  centsToReais,
  reaisToCents,
  spendPercent,
  useSpendMutations,
  useSpendStatus,
  type SpendStatus,
} from "@/lib/eva/operacao-f14";

const brl = (cents: number) =>
  (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });

function Gauge({ label, spent, limit }: { label: string; spent: number; limit: number | null }) {
  const pct = spendPercent(spent, limit);
  const tone = pct === null ? "neutral" : pct >= 100 ? "danger" : pct >= 80 ? "warning" : "success";
  return (
    <div className="flex items-center justify-between gap-3 text-sm">
      <span>
        {label}: <strong>{brl(spent)}</strong>
        {limit ? ` de ${brl(limit)}` : " (sem limite)"}
      </span>
      {pct !== null ? <StatusBadge tone={tone}>{pct}%</StatusBadge> : null}
    </div>
  );
}

function SpendForm({
  empresaId,
  integrationKey,
  status,
  usesChars,
}: {
  empresaId: string;
  integrationKey: string;
  status: SpendStatus;
  usesChars: boolean;
}) {
  const { save, resume } = useSpendMutations(empresaId, integrationKey);
  const [daily, setDaily] = useState(centsToReais(status.dailyLimitCents));
  const [monthly, setMonthly] = useState(centsToReais(status.monthlyLimitCents));
  const [pause, setPause] = useState(status.pauseOnExceed);
  const [unit, setUnit] = useState(
    centsToReais(
      status.unitCostCentsPer1kChars ? Math.round(status.unitCostCentsPer1kChars) : null,
    ),
  );

  const submit = () => {
    const dailyCents = reaisToCents(daily);
    const monthlyCents = reaisToCents(monthly);
    if (Number.isNaN(dailyCents) || Number.isNaN(monthlyCents)) {
      toast.error("Use um valor em reais maior que zero, ou deixe em branco para não limitar.");
      return;
    }
    if (dailyCents !== null && monthlyCents !== null && dailyCents > monthlyCents) {
      toast.error("O limite diário não pode passar do mensal.");
      return;
    }
    const unitCents = reaisToCents(unit);
    save.mutate(
      {
        dailyCents,
        monthlyCents,
        pauseOnExceed: pause,
        unitCost: usesChars && unitCents !== null && !Number.isNaN(unitCents) ? unitCents : null,
      },
      {
        onSuccess: () => toast.success("Limites salvos."),
        onError: () => toast.error("Não deu para salvar agora. Tente de novo."),
      },
    );
  };

  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-2">
        <div>
          <Label htmlFor={`gasto-dia-${integrationKey}`}>Limite por dia (R$)</Label>
          <Input
            id={`gasto-dia-${integrationKey}`}
            inputMode="decimal"
            placeholder="sem limite"
            value={daily}
            onChange={(e) => setDaily(e.target.value)}
          />
        </div>
        <div>
          <Label htmlFor={`gasto-mes-${integrationKey}`}>Limite por mês (R$)</Label>
          <Input
            id={`gasto-mes-${integrationKey}`}
            inputMode="decimal"
            placeholder="sem limite"
            value={monthly}
            onChange={(e) => setMonthly(e.target.value)}
          />
        </div>
        {usesChars ? (
          <div className="sm:col-span-2">
            <Label htmlFor={`gasto-custo-${integrationKey}`}>Custo por mil caracteres (R$)</Label>
            <Input
              id={`gasto-custo-${integrationKey}`}
              inputMode="decimal"
              placeholder="ex.: 0,30"
              value={unit}
              onChange={(e) => setUnit(e.target.value)}
            />
            <p className="mt-1 text-xs text-muted-foreground">
              A ElevenLabs cobra por caractere; sem este valor o gasto aparece como R$ 0,00.
            </p>
          </div>
        ) : null}
      </div>
      <div className="flex items-center gap-3">
        <Switch id={`gasto-pausa-${integrationKey}`} checked={pause} onCheckedChange={setPause} />
        <Label htmlFor={`gasto-pausa-${integrationKey}`}>
          Pausar a integração quando chegar a 100%
        </Label>
      </div>
      <div className="flex flex-wrap gap-2">
        <Button type="button" disabled={save.isPending} onClick={submit}>
          Salvar limites
        </Button>
        {status.pausedAt ? (
          <Button
            type="button"
            variant="outline"
            disabled={resume.isPending}
            onClick={() =>
              resume.mutate(undefined, {
                onSuccess: () => toast.success("Integração liberada."),
                onError: () => toast.error("Não deu para liberar agora."),
              })
            }
          >
            Liberar integração pausada
          </Button>
        ) : null}
      </div>
    </div>
  );
}

/** Item 36: limite diário/mensal de gasto no ajuste da integração (alerta em 80% e 100%, pausa opcional). */
export function SpendLimitCard({
  empresaId,
  integrationKey,
  title,
}: {
  empresaId: string;
  integrationKey: string;
  title: string;
}) {
  const query = useSpendStatus(empresaId, integrationKey);
  const status = query.data;
  return (
    <GlassCard className="min-w-0 space-y-4 p-5 sm:p-6" data-testid={`gasto-${integrationKey}`}>
      <div className="flex items-center justify-between gap-3">
        <h3 className="text-base font-semibold">Limite de gasto · {title}</h3>
        {status?.pausedAt ? (
          <StatusBadge tone="danger">
            Pausada ({status.pausedReason === "mensal" ? "limite mensal" : "limite diário"})
          </StatusBadge>
        ) : null}
      </div>
      {query.isError ? (
        <p className="text-sm text-muted-foreground">
          Os limites ficam disponíveis só para a Diretoria. Se você é da Diretoria, atualize a
          página.
        </p>
      ) : status ? (
        <>
          {!status.enabled ? (
            <p className="text-sm text-muted-foreground">
              Os avisos e a pausa só funcionam depois que o dono ligar a flag{" "}
              <code>eva.limites_gasto_integracao</code>. Você já pode cadastrar os limites.
            </p>
          ) : null}
          <Gauge label="Hoje" spent={status.spentDayCents} limit={status.dailyLimitCents} />
          <Gauge label="No mês" spent={status.spentMonthCents} limit={status.monthlyLimitCents} />
          <SpendForm
            key={`${status.dailyLimitCents}|${status.monthlyLimitCents}|${status.pauseOnExceed}|${status.unitCostCentsPer1kChars}`}
            empresaId={empresaId}
            integrationKey={integrationKey}
            status={status}
            usesChars={integrationKey === "elevenlabs"}
          />
        </>
      ) : (
        <p className="text-sm text-muted-foreground">Carregando…</p>
      )}
    </GlassCard>
  );
}

export const AI_SPEND_PROVIDERS = [
  { key: "openai", title: "OpenAI" },
  { key: "gemini", title: "Gemini" },
  { key: "deepseek", title: "DeepSeek" },
  { key: "anthropic", title: "Claude (Anthropic)" },
] as const;

/** Lista dos provedores de IA: cada um com o próprio limite. */
export function AiSpendLimitsSection({ empresaId }: { empresaId: string }) {
  return (
    <section className="space-y-4" data-testid="limites-gasto-ia">
      <h2 className="text-lg font-semibold">Limites de gasto dos provedores de IA</h2>
      <div className="grid gap-4 xl:grid-cols-2">
        {AI_SPEND_PROVIDERS.map((p) => (
          <SpendLimitCard
            key={p.key}
            empresaId={empresaId}
            integrationKey={p.key}
            title={p.title}
          />
        ))}
      </div>
    </section>
  );
}
