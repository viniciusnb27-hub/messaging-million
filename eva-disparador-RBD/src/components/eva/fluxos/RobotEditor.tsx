import { useCallback, useEffect, useState } from "react";
import { ArrowLeft, Save } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  VARIABLE_HINTS,
  fetchRobot,
  restoreRobot,
  robotErrorText,
  robotInfo,
  robotStatusLabel,
  saveRobot,
  textLabel,
  unknownVariables,
  type RobotDetail,
  type RobotKey,
  type Runtime,
  type SupervisorSummary,
} from "@/lib/eva/agentes-unificados";
import { RuntimeFields } from "./RuntimeFields";
import { VersionList } from "./VersionList";

type Props = {
  empresaId: string;
  robot: RobotKey;
  voiceAllowed: boolean;
  supervisor: SupervisorSummary | null;
  onBack: () => void;
  onChanged: () => void;
};

const NO_TEXT: Record<string, string> = {
  conciliacao:
    "Este robô não envia mensagens: ele compara pagamentos e avisa a Diretoria. O Supervisor passa a incluir esta conferência entre as checagens dele.",
  humano_b2b:
    "Este robô não tem texto próprio: ele passa a conversa para um vendedor com o resumo do que o cliente já contou.",
  supervisor: "O Supervisor não envia mensagens para clientes.",
};

/** Editor de um robô: os textos que ele realmente usa, horário, limite por chip, IA e voz. */
export function RobotEditor({
  empresaId,
  robot,
  voiceAllowed,
  supervisor,
  onBack,
  onChanged,
}: Props) {
  const info = robotInfo(robot)!;
  const [detail, setDetail] = useState<RobotDetail | null>(null);
  const [failed, setFailed] = useState(false);
  const [texts, setTexts] = useState<Record<string, string>>({});
  const [start, setStart] = useState("");
  const [end, setEnd] = useState("");
  const [chip, setChip] = useState("");
  const [runtime, setRuntime] = useState<Runtime | null>(null);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try {
      const d = await fetchRobot(empresaId, robot);
      setDetail(d);
      setTexts(Object.fromEntries(d.texts.map((t) => [t.key, t.body])));
      setStart(d.settings.businessStart ?? "");
      setEnd(d.settings.businessEnd ?? "");
      setChip(d.settings.maxPerChipDay === null ? "" : String(d.settings.maxPerChipDay));
      setRuntime(d.runtime);
      setFailed(false);
    } catch {
      setFailed(true);
    }
  }, [empresaId, robot]);

  useEffect(() => {
    void load();
  }, [load]);

  const save = async () => {
    if (!detail || !runtime) return;
    for (const [key, body] of Object.entries(texts)) {
      const bad = unknownVariables(body, info.variables);
      if (bad.length > 0) {
        toast.error(
          `${textLabel(key)}: variável desconhecida ${bad.map((b) => `{{${b}}}`).join(", ")}.`,
        );
        return;
      }
    }
    setBusy(true);
    try {
      await saveRobot(empresaId, robot, {
        texts,
        settings: {
          businessStart: start || null,
          businessEnd: end || null,
          maxPerChipDay: chip === "" ? null : Number(chip),
        },
        runtime,
        note,
      });
      setNote("");
      toast.success("Salvo. Uma versão nova foi registrada.");
      await load();
      onChanged();
    } catch (e) {
      toast.error(robotErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  const restore = async (version: number) => {
    setBusy(true);
    try {
      await restoreRobot(empresaId, robot, version);
      toast.success(`Voltou para a versão ${version}.`);
      await load();
      onChanged();
    } catch (e) {
      toast.error(robotErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  const hasWindow = detail !== null && detail.settings.businessStart !== null;
  const status = robot === "supervisor" ? (supervisor?.enabled ?? null) : (detail?.enabled ?? null);

  return (
    <div className="space-y-5" data-testid="robo-editor">
      <Button variant="ghost" size="sm" onClick={onBack} className="-ml-2">
        <ArrowLeft className="mr-2 h-4 w-4" /> Todos os agentes
      </Button>

      <GlassCard className="space-y-2 p-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div className="min-w-0">
            <h2 className="text-lg font-semibold">{info.name}</h2>
            <p className="text-sm text-muted-foreground">{info.funcao}</p>
          </div>
          <StatusBadge tone={status ? "success" : "neutral"}>
            {robotStatusLabel(status)}
          </StatusBadge>
        </div>
        <p className="text-xs text-muted-foreground">
          Aqui você edita o que o robô diz e quando. Ligar e desligar fica nas Chaves da Diretoria;
          salvar um texto nunca liga o robô.
        </p>
      </GlassCard>

      {failed ? (
        <GlassCard className="space-y-3 p-5">
          <p className="text-sm">Não foi possível carregar este robô.</p>
          <Button variant="outline" onClick={() => void load()}>
            Tentar de novo
          </Button>
        </GlassCard>
      ) : !detail || !runtime ? (
        <GlassCard className="flex justify-center py-12">
          <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        </GlassCard>
      ) : (
        <>
          {robot === "supervisor" ? (
            <GlassCard className="p-5">
              <div data-testid="supervisor-resumo">
                <h3 className="mb-3 text-sm font-medium">Hoje</h3>
                <dl className="grid grid-cols-3 gap-3 text-center">
                  {(
                    [
                      ["Checagens", supervisor?.checksToday],
                      ["Problemas abertos", supervisor?.openIssues],
                      ["Corrigidos", supervisor?.fixed],
                    ] as const
                  ).map(([label, value]) => (
                    <div key={label}>
                      <dd className="text-2xl font-semibold">{value ?? "—"}</dd>
                      <dt className="text-xs text-muted-foreground">{label}</dt>
                    </div>
                  ))}
                </dl>
                <p className="mt-3 text-xs text-muted-foreground">
                  As checagens são regras fixas, sem IA. A IA só resume e explica o que foi achado.
                </p>
              </div>
            </GlassCard>
          ) : null}

          {info.hasTexts ? (
            <GlassCard className="space-y-5 p-5">
              <h3 className="text-sm font-medium">Textos que o robô envia</h3>
              {detail.texts.map((t) => {
                const id = `texto-${t.key.replace(/[^a-z0-9]/gi, "-")}`;
                const bad = unknownVariables(texts[t.key] ?? "", info.variables);
                return (
                  <div key={t.key} className="space-y-2">
                    <Label htmlFor={id} className="flex flex-wrap items-center gap-2">
                      {textLabel(t.key)}
                      {t.custom ? (
                        <span className="rounded-full bg-primary/10 px-2 py-0.5 text-xs text-primary">
                          editado
                        </span>
                      ) : null}
                    </Label>
                    <Textarea
                      id={id}
                      rows={3}
                      value={texts[t.key] ?? ""}
                      onChange={(e) => setTexts((cur) => ({ ...cur, [t.key]: e.target.value }))}
                    />
                    {bad.length > 0 ? (
                      <p className="text-xs text-destructive">
                        Variável desconhecida: {bad.map((b) => `{{${b}}}`).join(", ")}
                      </p>
                    ) : null}
                  </div>
                );
              })}
              <p className="text-xs text-muted-foreground">
                Variáveis que você pode usar:{" "}
                {info.variables.map((v) => `{{${v}}} (${VARIABLE_HINTS[v] ?? v})`).join(", ")}. Quem
                responde SAIR não recebe mais mensagens, em qualquer texto.
              </p>
            </GlassCard>
          ) : (
            <GlassCard className="p-5">
              <p className="text-sm text-muted-foreground">{NO_TEXT[robot]}</p>
            </GlassCard>
          )}

          {hasWindow || detail.settings.maxPerChipDay !== null ? (
            <GlassCard className="space-y-4 p-5">
              <h3 className="text-sm font-medium">Horário e chips</h3>
              <div className="grid gap-4 sm:grid-cols-3">
                {hasWindow ? (
                  <>
                    <div className="space-y-2">
                      <Label htmlFor="robo-inicio">Começa às</Label>
                      <Input
                        id="robo-inicio"
                        type="time"
                        min="08:00"
                        max="20:00"
                        value={start}
                        onChange={(e) => setStart(e.target.value)}
                      />
                    </div>
                    <div className="space-y-2">
                      <Label htmlFor="robo-fim">Termina às</Label>
                      <Input
                        id="robo-fim"
                        type="time"
                        min="08:00"
                        max="20:00"
                        value={end}
                        onChange={(e) => setEnd(e.target.value)}
                      />
                    </div>
                  </>
                ) : null}
                {detail.settings.maxPerChipDay !== null ? (
                  <div className="space-y-2">
                    <Label htmlFor="robo-chip">Limite por chip, por dia</Label>
                    <Input
                      id="robo-chip"
                      type="number"
                      inputMode="numeric"
                      min={0}
                      max={1000}
                      value={chip}
                      onChange={(e) => setChip(e.target.value)}
                    />
                  </div>
                ) : null}
              </div>
              <p className="text-xs text-muted-foreground">
                O envio só acontece entre 8h e 20h, mesmo que você escolha outro horário. Os chips
                são os mesmos da conversa do cliente.
              </p>
            </GlassCard>
          ) : null}

          <GlassCard className="space-y-4 p-5">
            <h3 className="text-sm font-medium">IA e voz</h3>
            <RuntimeFields
              idPrefix="robo"
              value={runtime}
              onChange={setRuntime}
              voiceAllowed={voiceAllowed}
              showAi={info.usesAi}
              showVoice={info.sendsMessages}
            />
          </GlassCard>

          <GlassCard className="space-y-4 p-5">
            <div className="space-y-2">
              <Label htmlFor="robo-nota">O que mudou (opcional)</Label>
              <Input
                id="robo-nota"
                value={note}
                maxLength={300}
                onChange={(e) => setNote(e.target.value)}
              />
            </div>
            <Button onClick={() => void save()} disabled={busy}>
              <Save className="mr-2 h-4 w-4" />
              {busy ? "Salvando…" : "Salvar"}
            </Button>
          </GlassCard>

          <GlassCard className="space-y-3 p-5">
            <h3 className="text-sm font-medium">Versões</h3>
            <VersionList
              versions={detail.versions}
              busy={busy}
              onRestore={(v) => void restore(v)}
            />
          </GlassCard>
        </>
      )}
    </div>
  );
}
