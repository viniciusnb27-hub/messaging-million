import { useEffect, useRef, useState } from "react";
import { AudioLines, Play, RefreshCw, Trash2 } from "lucide-react";
import { StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { describeError } from "@/lib/eva/conversation-errors";
import {
  useElevenVoices,
  useRenderVoiceLibrary,
  useVoiceCostReport,
  useVoiceEconomyConfigure,
  useVoiceEconomyOverview,
  useVoiceItemPreview,
  useVoiceLibraryItemAction,
  useVoiceLibraryList,
  useVoiceSample,
  type VoiceLibraryRow,
} from "@/lib/eva/voice-economy-client";

const STATUS: Record<
  VoiceLibraryRow["voiceStatus"],
  { label: string; tone: "success" | "warning" | "neutral" | "danger" }
> = {
  ready: { label: "Pronta", tone: "success" },
  pending: { label: "A gerar", tone: "warning" },
  generating: { label: "Gerando", tone: "warning" },
  failed: { label: "Falhou", tone: "danger" },
  retired: { label: "Removida", tone: "neutral" },
};

function Section({
  title,
  hint,
  children,
  testId,
}: {
  title: string;
  hint?: string;
  children: React.ReactNode;
  testId?: string;
}) {
  return (
    <section className="space-y-3" data-testid={testId}>
      <div>
        <h3 className="text-sm font-semibold">{title}</h3>
        {hint ? <p className="mt-1 text-xs text-muted-foreground">{hint}</p> : null}
      </div>
      {children}
    </section>
  );
}

/** Toca um link de áudio assinado (amostra de voz ou resposta da biblioteca). */
function useAudioPlayer() {
  const ref = useRef<HTMLAudioElement | null>(null);
  useEffect(() => () => ref.current?.pause(), []);
  return (url: string) => {
    ref.current?.pause();
    ref.current = new Audio(url);
    void ref.current.play();
  };
}

function Counter({ label, value }: { label: string; value: number | string }) {
  return (
    <div className="rounded-2xl border border-border/70 p-3">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="mt-1 text-xl font-semibold tabular-nums">{value}</p>
    </div>
  );
}

function numberOr(value: string, fallback: number) {
  const n = Number(value);
  return Number.isFinite(n) ? Math.round(n) : fallback;
}

export function VoiceEconomyPanel({ empresaId }: { empresaId: string }) {
  const overview = useVoiceEconomyOverview(empresaId);
  const cost = useVoiceCostReport(empresaId);
  const library = useVoiceLibraryList(empresaId);
  const configure = useVoiceEconomyConfigure(empresaId);
  const itemAction = useVoiceLibraryItemAction();
  const render = useRenderVoiceLibrary();
  const sample = useVoiceSample();
  const preview = useVoiceItemPreview();
  const play = useAudioPlayer();
  const [choosing, setChoosing] = useState(false);
  const voices = useElevenVoices(choosing);
  const [limits, setLimits] = useState({
    perDay: "50",
    everyN: "3",
    seconds: "30",
    chars: "20000",
  });

  const settings = overview.data?.settings;
  useEffect(() => {
    if (!settings) return;
    setLimits({
      perDay: String(settings.maxNewAudiosPerDay),
      everyN: String(settings.newAudioEveryNMessages),
      seconds: String(settings.maxSeconds),
      chars: String(settings.maxCharsPerDay),
    });
  }, [settings]);

  if (overview.isError)
    return (
      <p role="alert" className="text-sm text-destructive">
        Não foi possível ler os ajustes da resposta em voz agora.
      </p>
    );
  if (!overview.data || !settings)
    return <p className="text-sm text-muted-foreground">Lendo os ajustes de voz…</p>;

  const data = overview.data;
  const today = cost.data?.today;
  const rows = (library.data ?? []).filter((row) => row.voiceStatus !== "retired");
  const pending = rows.filter((row) => row.voiceStatus !== "ready").length;
  const canRender = settings.voiceChosen && pending > 0 && !render.isPending;
  const error = (query: { error: unknown }, fallback: string) =>
    describeError(query.error, fallback);

  return (
    <div className="space-y-8" data-testid="voice-economy-panel">
      <Section
        title="Resposta em voz"
        hint="A Eva só responde em voz quando o cliente manda áudio. Fora disso, responde em texto."
        testId="voice-economy-switch"
      >
        <div className="flex items-center justify-between gap-4 rounded-2xl border border-border/70 p-4">
          <Label htmlFor="voice-reply-switch" className="text-sm font-medium">
            Responder em voz
          </Label>
          <Switch
            id="voice-reply-switch"
            checked={data.enabled}
            disabled={configure.isPending || (!data.enabled && data.deviceCount === 0)}
            onCheckedChange={(enabled) =>
              configure.mutate({
                enabled,
                reason: enabled
                  ? "Ligar resposta em voz pelo cartão"
                  : "Desligar resposta em voz pelo cartão",
              })
            }
          />
        </div>
        {data.deviceCount === 0 && !data.enabled ? (
          <p className="text-xs text-muted-foreground">
            Falta definir o número de envio. A equipe técnica faz isso uma vez.
          </p>
        ) : null}
        {data.products.length > 0 ? (
          <ul className="divide-y divide-border/70 rounded-xl border border-border/70">
            {data.products.map((product) => (
              <li key={product.id} className="flex items-center justify-between gap-3 px-4 py-3">
                <div className="min-w-0">
                  <p className="text-sm font-medium">{product.name}</p>
                  <p className="text-xs text-muted-foreground">
                    {product.ready} de {product.total} respostas com áudio
                  </p>
                </div>
                <Switch
                  aria-label={`Respostas prontas em voz para ${product.name}`}
                  checked={product.enabled}
                  disabled={configure.isPending}
                  onCheckedChange={(on) =>
                    configure.mutate({
                      reason: `${on ? "Ligar" : "Desligar"} respostas prontas de ${product.name}`,
                      disabledProductIds: data.products
                        .filter((p) => (p.id === product.id ? !on : !p.enabled))
                        .map((p) => p.id),
                    })
                  }
                />
              </li>
            ))}
          </ul>
        ) : null}
        {configure.isError ? (
          <p role="alert" className="text-sm text-destructive">
            {error(configure, "Não foi possível salvar.")}
          </p>
        ) : null}
      </Section>

      <Section
        title="Escolher voz"
        hint={
          settings.voiceChosen
            ? "Voz escolhida. Para trocar, ouça as amostras e use outra."
            : "Escolha a voz da Eva antes de gerar a biblioteca."
        }
        testId="voice-economy-voices"
      >
        <StatusBadge tone={settings.voiceChosen ? "success" : "warning"}>
          {settings.voiceChosen ? "Voz escolhida" : "Voz ainda não escolhida"}
        </StatusBadge>
        {!choosing ? (
          <div>
            <Button variant="outline" className="min-h-11" onClick={() => setChoosing(true)}>
              <AudioLines aria-hidden="true" />
              Escolher voz
            </Button>
          </div>
        ) : voices.isPending ? (
          <p className="text-sm text-muted-foreground">Buscando as vozes da conta…</p>
        ) : voices.isError ? (
          <p role="alert" className="text-sm text-destructive">
            {error(voices, "Não foi possível buscar as vozes agora.")}
          </p>
        ) : (
          <ul className="divide-y divide-border/70 rounded-xl border border-border/70">
            {(voices.data ?? []).map((voice) => (
              <li
                key={voice.voiceId}
                className="flex flex-wrap items-center justify-between gap-3 px-4 py-3"
              >
                <div className="min-w-0">
                  <p className="text-sm font-medium">
                    {voice.name}
                    {voice.voiceId === data.voiceId ? " (voz atual)" : ""}
                  </p>
                  <p className="text-xs text-muted-foreground">
                    {voice.isPortuguese ? "Português" : "Outro idioma"}
                    {voice.gender
                      ? ` · ${voice.gender === "female" ? "feminina" : voice.gender === "male" ? "masculina" : voice.gender}`
                      : ""}
                  </p>
                </div>
                <div className="flex gap-2">
                  <Button
                    variant="outline"
                    size="sm"
                    className="min-h-11"
                    disabled={sample.isPending}
                    onClick={() => sample.mutate(voice.voiceId, { onSuccess: play })}
                  >
                    <Play aria-hidden="true" />
                    Ouvir amostra
                  </Button>
                  <Button
                    size="sm"
                    className="min-h-11"
                    disabled={configure.isPending}
                    onClick={() =>
                      configure.mutate(
                        { voiceId: voice.voiceId, reason: `Escolher a voz ${voice.name}` },
                        { onSuccess: () => setChoosing(false) },
                      )
                    }
                  >
                    Usar esta voz
                  </Button>
                </div>
              </li>
            ))}
            {(voices.data ?? []).length === 0 ? (
              <li className="px-4 py-3 text-sm text-muted-foreground">
                Nenhuma voz encontrada nesta conta.
              </li>
            ) : null}
          </ul>
        )}
        {sample.isError ? (
          <p role="alert" className="text-sm text-destructive">
            {error(sample, "Não foi possível gerar a amostra.")}
          </p>
        ) : null}
      </Section>

      <Section
        title="Limites"
        hint="Ao bater um limite, a Eva responde em texto. Respostas da biblioteca não contam."
        testId="voice-economy-limits"
      >
        <div className="grid gap-3 sm:grid-cols-2">
          {(
            [
              ["perDay", "Áudios novos por dia"],
              ["everyN", "1 áudio novo a cada quantas mensagens"],
              ["seconds", "Duração máxima (segundos)"],
              ["chars", "Caracteres novos por dia"],
            ] as const
          ).map(([key, label]) => (
            <div key={key} className="space-y-1.5">
              <Label htmlFor={`voice-limit-${key}`}>{label}</Label>
              <Input
                id={`voice-limit-${key}`}
                inputMode="numeric"
                className="min-h-11"
                value={limits[key]}
                onChange={(event) => setLimits({ ...limits, [key]: event.target.value })}
              />
            </div>
          ))}
        </div>
        <Button
          className="min-h-11"
          disabled={configure.isPending}
          onClick={() =>
            configure.mutate({
              reason: "Ajustar limites da resposta em voz pelo cartão",
              maxNewAudiosPerDay: numberOr(limits.perDay, settings.maxNewAudiosPerDay),
              newAudioEveryNMessages: numberOr(limits.everyN, settings.newAudioEveryNMessages),
              maxSeconds: numberOr(limits.seconds, settings.maxSeconds),
              maxCharsPerDay: numberOr(limits.chars, settings.maxCharsPerDay),
            })
          }
        >
          {configure.isPending ? "Salvando…" : "Salvar limites"}
        </Button>
        {configure.isSuccess ? (
          <p role="status" className="text-sm">
            Salvo.
          </p>
        ) : null}
      </Section>

      <Section
        title="Custo de hoje"
        hint="Biblioteca é áudio pronto (sem custo). Gerado é áudio novo, cobrado por caractere."
        testId="voice-economy-cost"
      >
        {cost.isError ? (
          <p role="alert" className="text-sm text-destructive">
            Não foi possível ler o custo agora.
          </p>
        ) : (
          <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
            <Counter label="Da biblioteca" value={today?.library ?? 0} />
            <Counter label="Gerados" value={today?.generated ?? 0} />
            <Counter label="Só texto (limite)" value={today?.text ?? 0} />
            <Counter label="Caracteres gerados" value={today?.generatedChars ?? 0} />
          </div>
        )}
        {(cost.data?.days.length ?? 0) > 1 ? (
          <ul className="divide-y divide-border/70 rounded-xl border border-border/70 text-sm">
            {cost.data!.days.map((day) => (
              <li key={day.day} className="flex flex-wrap justify-between gap-2 px-4 py-2.5">
                <span>{day.day.split("-").reverse().join("/")}</span>
                <span className="text-muted-foreground">
                  {day.library} da biblioteca · {day.generated} gerados · {day.generatedChars}{" "}
                  caracteres
                </span>
              </li>
            ))}
          </ul>
        ) : null}
      </Section>

      <Section
        title="Respostas prontas em áudio"
        hint="As respostas mais usadas, sem dados do cliente. O áudio é gerado uma vez e reaproveitado sempre. Respostas novas que se repetem entram aqui sozinhas."
        testId="voice-economy-library"
      >
        <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
          <Button className="min-h-11" disabled={!canRender} onClick={() => render.mutate()}>
            <AudioLines aria-hidden="true" />
            {render.isPending ? "Gerando…" : "Gerar biblioteca"}
          </Button>
          <p className="text-xs text-muted-foreground">
            {!settings.voiceChosen
              ? "Escolha a voz primeiro."
              : pending === 0
                ? "Todas as respostas já têm áudio."
                : `${pending} resposta${pending === 1 ? "" : "s"} sem áudio.`}
          </p>
        </div>
        {render.isSuccess ? (
          <p role="status" className="text-sm">
            {render.data.rendered} áudios gerados
            {render.data.failed > 0 ? `, ${render.data.failed} falharam` : ""}.
          </p>
        ) : null}
        {render.isError ? (
          <p role="alert" className="text-sm text-destructive">
            {error(render, "Não foi possível gerar a biblioteca.")}
          </p>
        ) : null}
        {library.isError ? (
          <p role="alert" className="text-sm text-destructive">
            Não foi possível ler a biblioteca agora.
          </p>
        ) : (
          <ul className="divide-y divide-border/70 rounded-xl border border-border/70">
            {rows.map((row) => (
              <li key={row.id} className="space-y-2 px-4 py-3">
                <div className="flex flex-wrap items-start justify-between gap-3">
                  <div className="min-w-0">
                    <p className="text-sm font-medium">{row.question}</p>
                    <p className="text-xs text-muted-foreground">
                      {row.category}
                      {row.origin === "auto" ? " · entrou sozinha" : ""} · usada {row.useCount}{" "}
                      {row.useCount === 1 ? "vez" : "vezes"}
                    </p>
                  </div>
                  <StatusBadge tone={STATUS[row.voiceStatus].tone} className="shrink-0">
                    {STATUS[row.voiceStatus].label}
                  </StatusBadge>
                </div>
                <div className="flex flex-wrap gap-2">
                  <Button
                    variant="outline"
                    size="sm"
                    className="min-h-11"
                    disabled={row.voiceStatus !== "ready" || preview.isPending}
                    onClick={() => preview.mutate(row.id, { onSuccess: play })}
                  >
                    <Play aria-hidden="true" />
                    Ouvir
                  </Button>
                  <Button
                    variant="outline"
                    size="sm"
                    className="min-h-11"
                    disabled={itemAction.isPending || row.voiceStatus === "pending"}
                    onClick={() => itemAction.mutate({ itemId: row.id, action: "regenerate" })}
                  >
                    <RefreshCw aria-hidden="true" />
                    Regenerar
                  </Button>
                  <Button
                    variant="ghost"
                    size="sm"
                    className="min-h-11"
                    disabled={itemAction.isPending}
                    onClick={() => itemAction.mutate({ itemId: row.id, action: "remove" })}
                  >
                    <Trash2 aria-hidden="true" />
                    Remover
                  </Button>
                </div>
              </li>
            ))}
            {rows.length === 0 && !library.isPending ? (
              <li className="px-4 py-3 text-sm text-muted-foreground">
                Nenhuma resposta na biblioteca ainda.
              </li>
            ) : null}
          </ul>
        )}
        {preview.isError ? (
          <p role="alert" className="text-sm text-destructive">
            {error(preview, "Não foi possível tocar este áudio.")}
          </p>
        ) : null}
      </Section>
    </div>
  );
}
