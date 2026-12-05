import { useEffect, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ArrowDown, ArrowUp, Plus, Trash2 } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Progress } from "@/components/ui/progress";
import { Skeleton } from "@/components/ui/skeleton";
import { Switch } from "@/components/ui/switch";
import {
  describeBaseError,
  fetchBasePanel,
  fetchBaseSegments,
  saveBaseSegments,
} from "@/lib/eva/campaigns/lead-base-client";
import {
  DEFAULT_SEGMENT_BONUS,
  MAX_SEGMENTS,
  formToSegments,
  segmentBonus,
  segmentKeyFromName,
  segmentsToForm,
  type SegmentForm,
} from "@/lib/eva/lead-vault/segments";

/**
 * Segmentos e piloto no cartão "Base de Leads". A tabela de segmentos é do dono: nome, CNAEs, ordem
 * (da venda mais fácil para a mais difícil) e horário de envio. A posição vira um bônus na prioridade da
 * fila. Mostra também o piloto por praça: a fila fica pronta e o disparo continua desligado.
 * Só a Diretoria vê. Nenhum telefone aqui.
 */

const n = (value: number) => value.toLocaleString("pt-BR");
const PRODUCT = "mobimedical";

export function LeadBaseSegmentsPanel({ empresaId }: { empresaId: string }) {
  const client = useQueryClient();
  const panel = useQuery({
    queryKey: ["eva", "lead-base-panel", empresaId],
    queryFn: () => fetchBasePanel(empresaId),
    retry: false,
  });
  const enabled = panel.data?.enabled === true;
  const segments = useQuery({
    queryKey: ["eva", "lead-base-segments", empresaId, PRODUCT],
    queryFn: () => fetchBaseSegments(empresaId, PRODUCT),
    retry: false,
    enabled,
  });
  const [rows, setRows] = useState<SegmentForm[]>([]);
  const [maximum, setMaximum] = useState("20");
  const [step, setStep] = useState("3");
  const [problems, setProblems] = useState<string[]>([]);
  useEffect(() => {
    if (!segments.data) return;
    setRows(segmentsToForm(segments.data.segments));
    setMaximum(String(segments.data.bonus.maximum));
    setStep(String(segments.data.bonus.step));
    setProblems([]);
  }, [segments.data]);

  const bonus = {
    maximum: Number.isInteger(Number(maximum)) ? Number(maximum) : DEFAULT_SEGMENT_BONUS.maximum,
    step: Number.isInteger(Number(step)) ? Number(step) : DEFAULT_SEGMENT_BONUS.step,
  };
  const save = useMutation({
    mutationFn: async () => {
      const checked = formToSegments(rows);
      const errors = [...checked.errors];
      const max = Number(maximum);
      const stp = Number(step);
      if (!Number.isInteger(max) || max < 0 || max > 100)
        errors.push("O bônus máximo vai de 0 a 100.");
      if (!Number.isInteger(stp) || stp < 0 || stp > 50)
        errors.push("A queda por posição vai de 0 a 50.");
      if (errors.length > 0) {
        setProblems(errors);
        throw new Error("invalid");
      }
      setProblems([]);
      return saveBaseSegments({
        empresaId,
        product: PRODUCT,
        segments: checked.segments,
        bonus: { maximum: max, step: stp },
      });
    },
    onSuccess: () => {
      void client.invalidateQueries({ queryKey: ["eva", "lead-base-segments", empresaId] });
      void client.invalidateQueries({ queryKey: ["eva", "lead-base-regions", empresaId] });
    },
  });

  const patch = (index: number, change: Partial<SegmentForm>) =>
    setRows((list) => list.map((row, i) => (i === index ? { ...row, ...change } : row)));
  const move = (index: number, delta: number) =>
    setRows((list) => {
      const target = index + delta;
      if (target < 0 || target >= list.length) return list;
      const next = [...list];
      [next[index], next[target]] = [next[target], next[index]];
      return next;
    });
  const add = () =>
    setRows((list) => {
      if (list.length >= MAX_SEGMENTS) return list;
      const key = segmentKeyFromName("Novo segmento", new Set(list.map((r) => r.key)));
      return [...list, { key, name: "Novo segmento", cnaes: "", schedule: "8-20", active: true }];
    });

  if (!enabled) return null;
  const pilots = panel.data?.stats?.pilots ?? [];
  const publicFunnel = panel.data?.stats?.publicFunnel ?? 0;
  const prefixes = segments.data?.publicFunnelPrefixes ?? [];

  return (
    <GlassCard className="space-y-5 p-5" as="section">
      <div className="min-w-0">
        <h3 className="text-base font-semibold" data-testid="lead-base-segments">
          Segmentos e ordem de disparo
        </h3>
        <p className="mt-1 text-sm text-muted-foreground">
          Do segmento de venda mais fácil para o mais difícil. A posição na lista vira um bônus na
          prioridade da fila, e o resultado real ajuda a recalibrar. Cada segmento recebe no seu
          horário, sempre entre 8h e 20h.
        </p>
      </div>

      {segments.isLoading ? (
        <Skeleton className="h-20 w-full" />
      ) : segments.isError ? (
        <div className="space-y-3">
          <p role="alert" className="text-sm text-destructive">
            {describeBaseError(segments.error)}
          </p>
          <Button variant="outline" className="min-h-11" onClick={() => void segments.refetch()}>
            Tentar novamente
          </Button>
        </div>
      ) : (
        <>
          <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
            <div className="space-y-2">
              <Label htmlFor="seg-bonus-max">Bônus do 1º segmento</Label>
              <Input
                id="seg-bonus-max"
                inputMode="numeric"
                value={maximum}
                onChange={(e) => setMaximum(e.target.value)}
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="seg-bonus-step">Queda por posição</Label>
              <Input
                id="seg-bonus-step"
                inputMode="numeric"
                value={step}
                onChange={(e) => setStep(e.target.value)}
              />
            </div>
          </div>

          <ol className="space-y-3">
            {rows.map((row, index) => (
              <li key={row.key} className="space-y-3 rounded-xl border border-border/70 p-4">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <p className="text-sm font-medium">
                    {index + 1}º · bônus de {n(segmentBonus(index + 1, bonus))} pontos
                  </p>
                  <div className="flex items-center gap-1">
                    <Button
                      variant="ghost"
                      size="icon"
                      className="size-11"
                      aria-label={`Subir ${row.name}`}
                      disabled={index === 0}
                      onClick={() => move(index, -1)}
                    >
                      <ArrowUp aria-hidden="true" />
                    </Button>
                    <Button
                      variant="ghost"
                      size="icon"
                      className="size-11"
                      aria-label={`Descer ${row.name}`}
                      disabled={index === rows.length - 1}
                      onClick={() => move(index, 1)}
                    >
                      <ArrowDown aria-hidden="true" />
                    </Button>
                    <Button
                      variant="ghost"
                      size="icon"
                      className="size-11"
                      aria-label={`Tirar ${row.name}`}
                      onClick={() => setRows((list) => list.filter((_, i) => i !== index))}
                    >
                      <Trash2 aria-hidden="true" />
                    </Button>
                  </div>
                </div>
                <div className="grid gap-3 sm:grid-cols-2">
                  <div className="space-y-2">
                    <Label htmlFor={`seg-name-${row.key}`}>Nome</Label>
                    <Input
                      id={`seg-name-${row.key}`}
                      value={row.name}
                      onChange={(e) => patch(index, { name: e.target.value })}
                    />
                  </div>
                  <div className="space-y-2">
                    <Label htmlFor={`seg-hours-${row.key}`}>Horário de envio</Label>
                    <Input
                      id={`seg-hours-${row.key}`}
                      placeholder="8-10,14-16"
                      value={row.schedule}
                      onChange={(e) => patch(index, { schedule: e.target.value })}
                    />
                  </div>
                </div>
                <div className="space-y-2">
                  <Label htmlFor={`seg-cnae-${row.key}`}>
                    CNAEs (pelo começo do número, separados por vírgula)
                  </Label>
                  <Input
                    id={`seg-cnae-${row.key}`}
                    placeholder={
                      index === rows.length - 1 ? "Em branco = todos os demais" : "9602, 4789"
                    }
                    value={row.cnaes}
                    onChange={(e) => patch(index, { cnaes: e.target.value })}
                  />
                </div>
                <div className="flex items-center justify-between gap-3 rounded-xl border border-border/70 p-3">
                  <span className="text-sm">Segmento ativo</span>
                  <Switch
                    checked={row.active}
                    onCheckedChange={(checked) => patch(index, { active: checked })}
                    aria-label={`Segmento ${row.name} ativo`}
                  />
                </div>
              </li>
            ))}
          </ol>
          <Button
            variant="outline"
            className="min-h-11"
            disabled={rows.length >= MAX_SEGMENTS}
            onClick={add}
          >
            <Plus aria-hidden="true" />
            Adicionar segmento
          </Button>

          {problems.length > 0 ? (
            <ul role="alert" className="space-y-1 text-sm text-destructive">
              {problems.map((p) => (
                <li key={p}>{p}</li>
              ))}
            </ul>
          ) : null}
          <div className="flex flex-wrap items-center gap-3">
            <Button className="min-h-11" disabled={save.isPending} onClick={() => save.mutate()}>
              {save.isPending ? "Salvando…" : "Salvar segmentos"}
            </Button>
            {save.isSuccess ? (
              <span role="status" className="text-sm text-success">
                Salvo. As prioridades são refeitas aos poucos, à noite.
              </span>
            ) : null}
            {save.isError && problems.length === 0 ? (
              <span role="alert" className="text-sm text-destructive">
                {describeBaseError(save.error)}
              </span>
            ) : null}
          </div>
        </>
      )}

      <div className="rounded-xl border border-border/70 p-4">
        <p className="text-sm font-medium">Público e licitação</p>
        <p className="mt-1 text-sm text-muted-foreground">
          Órgão público, partido e associação política não são descartados: ficam guardados no funil
          Público/Licitação, fora do disparo automático
          {prefixes.length > 0 ? ` (CNAEs ${prefixes.join(", ")})` : ""}. Guardados agora:{" "}
          <strong>{n(publicFunnel)}</strong>.
        </p>
      </div>

      {pilots.map((pilot) => (
        <div key={pilot.key} className="space-y-3 border-t border-border/55 pt-5">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div className="min-w-0">
              <h4 className="text-sm font-semibold">{pilot.name}</h4>
              <p className="mt-1 text-sm text-muted-foreground">
                Fila pronta com cerca de {n(pilot.goal)} contatos de nota {n(pilot.minNote)} ou mais
                por segmento, em cada praça. O disparo continua desligado.
              </p>
            </div>
            <StatusBadge tone={pilot.active ? "success" : "neutral"}>
              {pilot.active ? "Montando a fila" : "Parado"}
            </StatusBadge>
          </div>
          <div className="grid gap-3 md:grid-cols-2">
            {pilot.pracas.map((praca) => (
              <div key={praca.key} className="rounded-xl border border-border/70 p-4">
                <p className="text-sm font-medium">{praca.name}</p>
                <ul className="mt-3 space-y-3">
                  {praca.segments.map((segment) => {
                    const done = segment.members >= pilot.goal;
                    return (
                      <li key={segment.key}>
                        <div className="flex items-baseline justify-between gap-3 text-sm">
                          <span className="min-w-0 truncate">{segment.name}</span>
                          <span className="tabular-nums text-muted-foreground">
                            {n(segment.members)} de {n(pilot.goal)}
                            {done ? " · completa" : ""}
                          </span>
                        </div>
                        <Progress
                          className="mt-1 h-2"
                          value={Math.min(100, Math.round((segment.members / pilot.goal) * 100))}
                          aria-label={`${segment.name} em ${praca.name}`}
                        />
                      </li>
                    );
                  })}
                </ul>
              </div>
            ))}
          </div>
          <p className="text-xs text-muted-foreground">
            Se um segmento não chegar à meta, a fila usa o que tiver. A validação do WhatsApp atende
            o piloto primeiro, e cada contato leva a praça para medir o resultado separado.
          </p>
        </div>
      ))}
    </GlassCard>
  );
}
