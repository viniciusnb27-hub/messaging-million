import { useState } from "react";
import { BellRing, Bot, Send } from "lucide-react";
import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  maskPhone,
  robotState,
  useAlertConfig,
  useAlertConfigMutations,
  useDispatchQueue,
  useSchedulerRobots,
  type AlertConfig,
  type RobotState,
} from "@/lib/eva/operacao-f14";
import { formatAge } from "@/lib/eva/system-health";

const ROBOT_LABEL: Record<
  RobotState,
  { text: string; tone: "success" | "danger" | "neutral" | "warning" }
> = {
  ok: { text: "Rodando", tone: "success" },
  error: { text: "Com erro", tone: "danger" },
  waiting: { text: "Ligado, ainda não rodou", tone: "warning" },
  off: { text: "Desligado", tone: "neutral" },
  silent: { text: "Sem sinal do agendador", tone: "warning" },
};

const FAILURE_TEXT: Record<string, string> = {
  http_error: "o robô respondeu com erro",
  timeout: "o robô demorou demais",
  unreachable: "não foi possível chamar o robô",
};

/** Item 38: ligado/desligado, última execução e erro de cada robô do agendador. */
export function SchedulerRobotsCard({ enabled }: { enabled: boolean }) {
  const robots = useSchedulerRobots(enabled);
  const rows = robots.data ?? [];
  const now = Date.now();
  const withState = rows.map((row) => ({ row, state: robotState(row, now) }));
  const errors = withState.filter((r) => r.state === "error").length;
  return (
    <GlassCard className="space-y-4 p-5" data-testid="robos-agendador">
      <div className="flex items-center justify-between gap-3">
        <h2 className="flex items-center gap-2 text-base font-semibold">
          <Bot className="h-4 w-4" aria-hidden /> Robôs do agendador
        </h2>
        <StatusBadge tone={errors ? "danger" : "neutral"}>
          {errors ? `${errors} com erro` : `${rows.filter((r) => r.enabled).length} ligados`}
        </StatusBadge>
      </div>
      {robots.isError ? (
        <p className="text-sm">
          Não foi possível ler o estado dos robôs. Tente atualizar a página.
        </p>
      ) : !rows.length ? (
        <p className="text-sm text-muted-foreground">
          O agendador ainda não publicou o estado dos robôs. Ele passa a aparecer aqui quando o
          envio do estado for ligado na VPS.
        </p>
      ) : (
        <ul className="max-h-96 divide-y divide-border/60 overflow-y-auto text-sm">
          {withState.map(({ row, state }) => (
            <li key={row.job} className="flex items-start justify-between gap-3 py-2">
              <div className="min-w-0">
                <p className="truncate font-medium">{row.job}</p>
                <p className="text-xs text-muted-foreground">
                  {row.lastRunAt
                    ? `última execução há ${formatAge(Math.max(0, Math.round((now - Date.parse(row.lastRunAt)) / 1000)))}`
                    : "sem execução registrada"}
                  {row.lastStatus === "failure"
                    ? ` · ${FAILURE_TEXT[row.failureKind ?? ""] ?? "falhou"}${row.failureStatus ? ` (HTTP ${row.failureStatus})` : ""} · ${row.consecutiveFailures} seguidas`
                    : ""}
                </p>
              </div>
              <StatusBadge tone={ROBOT_LABEL[state].tone}>{ROBOT_LABEL[state].text}</StatusBadge>
            </li>
          ))}
        </ul>
      )}
    </GlassCard>
  );
}

function AlertConfigForm({ config }: { config: AlertConfig }) {
  const { saveRecipient, saveSettings, removeRecipient } = useAlertConfigMutations();
  const [label, setLabel] = useState("");
  const [phone, setPhone] = useState("");
  const [deviceId, setDeviceId] = useState(config.deviceId ?? "");
  const [windowStart, setWindowStart] = useState(config.windowStart);
  const [windowEnd, setWindowEnd] = useState(config.windowEnd);
  const [cooldown, setCooldown] = useState(String(config.cooldownMinutes));
  const fail = (error: unknown) =>
    toast.error(
      error instanceof Error && error.message ? error.message : "Não deu para salvar agora.",
    );

  return (
    <div className="space-y-5">
      <div data-testid="numeros-automaticos">
        <p className="text-sm font-medium">C-level da empresa (automático)</p>
        <ul className="divide-y divide-border/60 text-sm">
          {config.autoRecipients.map((r) => (
            <li key={r.phone} className="flex items-center justify-between gap-3 py-2">
              <span className="font-medium">{r.label}</span>
              <span className="text-xs text-muted-foreground">{maskPhone(r.phone)}</span>
            </li>
          ))}
          {!config.autoRecipients.length ? (
            <li className="py-2 text-muted-foreground">
              Nenhum C-level com telefone confirmado no cadastro. Adicione um número extra abaixo.
            </li>
          ) : null}
        </ul>
        <p className="mt-1 text-xs text-muted-foreground">
          Todos recebem a mesma mensagem. O telefone vem do cadastro de cada usuário.
        </p>
      </div>
      <p className="text-sm font-medium">Números extras</p>
      <ul className="divide-y divide-border/60 text-sm" data-testid="numeros-alerta">
        {config.recipients.map((r) => (
          <li key={r.id} className="flex items-center justify-between gap-3 py-2">
            <div>
              <p className="font-medium">{r.label}</p>
              <p className="text-xs text-muted-foreground">{maskPhone(r.phone)}</p>
            </div>
            <Button
              type="button"
              variant="ghost"
              size="sm"
              disabled={removeRecipient.isPending}
              onClick={() => removeRecipient.mutate(r.id, { onError: fail })}
            >
              Remover
            </Button>
            <Switch
              checked={r.active}
              aria-label={`Receber alertas: ${r.label}`}
              onCheckedChange={(active) =>
                saveRecipient.mutate(
                  { id: r.id, label: r.label, phone: r.phone, active },
                  { onError: fail },
                )
              }
            />
          </li>
        ))}
        {!config.recipients.length ? (
          <li className="py-2 text-muted-foreground">Nenhum número extra.</li>
        ) : null}
      </ul>

      <div className="grid gap-3 sm:grid-cols-[1fr_1fr_auto] sm:items-end">
        <div>
          <Label htmlFor="alerta-nome">Nome</Label>
          <Input
            id="alerta-nome"
            value={label}
            onChange={(e) => setLabel(e.target.value)}
            maxLength={80}
          />
        </div>
        <div>
          <Label htmlFor="alerta-fone">WhatsApp (DDI+DDD+número)</Label>
          <Input
            id="alerta-fone"
            inputMode="numeric"
            placeholder="5511999998888"
            value={phone}
            onChange={(e) => setPhone(e.target.value)}
          />
        </div>
        <Button
          type="button"
          disabled={saveRecipient.isPending}
          onClick={() =>
            saveRecipient.mutate(
              { id: null, label, phone, active: true },
              {
                onSuccess: () => {
                  setLabel("");
                  setPhone("");
                  toast.success("Número cadastrado.");
                },
                onError: fail,
              },
            )
          }
        >
          Adicionar
        </Button>
      </div>

      <div className="grid gap-3 sm:grid-cols-4">
        <div className="sm:col-span-2">
          <Label htmlFor="alerta-chip">Chip preferido (opcional)</Label>
          <select
            id="alerta-chip"
            className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
            value={deviceId}
            onChange={(e) => setDeviceId(e.target.value)}
          >
            <option value="">Automático (qualquer chip conectado)</option>
            {config.devices.map((d) => (
              <option key={d.id} value={d.id}>
                {d.name}
              </option>
            ))}
          </select>
        </div>
        <div>
          <Label htmlFor="alerta-de">Horário: de</Label>
          <Input
            id="alerta-de"
            type="time"
            value={windowStart}
            onChange={(e) => setWindowStart(e.target.value)}
          />
        </div>
        <div>
          <Label htmlFor="alerta-ate">até</Label>
          <Input
            id="alerta-ate"
            type="time"
            value={windowEnd}
            onChange={(e) => setWindowEnd(e.target.value)}
          />
        </div>
        <div>
          <Label htmlFor="alerta-intervalo">Repetir a cada (min)</Label>
          <Input
            id="alerta-intervalo"
            inputMode="numeric"
            value={cooldown}
            onChange={(e) => setCooldown(e.target.value)}
          />
        </div>
        <div className="flex items-end">
          <Button
            type="button"
            variant="outline"
            disabled={saveSettings.isPending || !config.empresaId}
            onClick={() =>
              saveSettings.mutate(
                {
                  deviceId: deviceId || null,
                  empresaId: config.empresaId ?? "",
                  windowStart,
                  windowEnd,
                  cooldownMinutes: Number(cooldown),
                },
                { onSuccess: () => toast.success("Ajustes salvos."), onError: fail },
              )
            }
          >
            Salvar ajustes
          </Button>
        </div>
      </div>
      <p className="text-xs text-muted-foreground">
        Avisos: Asaas parado, chip caiu, erro em massa, fila travada, cobrança travada, limite de
        gasto e divergência na conciliação. Cada item avisa uma vez e só repete depois do intervalo;
        fora do horário ele espera abrir. A mensagem não leva dado de cliente.
      </p>
    </div>
  );
}

/** Item 34: o C-level cadastra e edita os números que recebem os alertas críticos. */
export function ClevelAlertNumbersCard({ enabled }: { enabled: boolean }) {
  const config = useAlertConfig(enabled);
  return (
    <GlassCard className="space-y-4 p-5" data-testid="alertas-clevel">
      <div className="flex items-center justify-between gap-3">
        <h2 className="flex items-center gap-2 text-base font-semibold">
          <BellRing className="h-4 w-4" aria-hidden /> Alertas no WhatsApp do C-level
        </h2>
        <StatusBadge tone={config.data?.enabled ? "success" : "neutral"}>
          {config.data?.enabled ? "Ligado" : "Desligado"}
        </StatusBadge>
      </div>
      {config.isError ? (
        <p className="text-sm">Não foi possível ler os números. Tente atualizar a página.</p>
      ) : config.data ? (
        <>
          {!config.data.enabled ? (
            <p className="text-sm text-muted-foreground">
              Cadastre os números agora; os avisos só saem depois que o dono ligar a flag{" "}
              <code>eva.alertas_clevel_whatsapp</code>.
            </p>
          ) : null}
          <AlertConfigForm
            key={`${config.data.deviceId}|${config.data.windowStart}|${config.data.windowEnd}|${config.data.cooldownMinutes}`}
            config={config.data}
          />
        </>
      ) : (
        <p className="text-sm text-muted-foreground">Carregando…</p>
      )}
    </GlassCard>
  );
}

/** Fila de disparos: ATIVA / PAUSADA. Pausada = a EVA só responde; transacional a cliente segue. */
export function DispatchQueueCard({
  enabled,
  empresaId,
}: {
  enabled: boolean;
  empresaId: string | null;
}) {
  const { status, set } = useDispatchQueue(enabled, empresaId);
  const s = status.data;
  const change = (active: boolean) =>
    set.mutate(
      { active, reason: null },
      {
        onSuccess: () =>
          toast.success(active ? "Fila de disparos ativada." : "Fila de disparos pausada."),
        onError: () => toast.error("Não deu para mudar agora. Tente de novo."),
      },
    );
  return (
    <GlassCard className="space-y-4 p-5" data-testid="fila-disparos">
      <div className="flex items-center justify-between gap-3">
        <h2 className="flex items-center gap-2 text-base font-semibold">
          <Send className="h-4 w-4" aria-hidden /> Fila de disparos
        </h2>
        <StatusBadge tone={s?.active ? "success" : "warning"}>
          {s ? (s.active ? "ATIVA" : "PAUSADA") : "Sem leitura"}
        </StatusBadge>
      </div>
      {status.isError ? (
        <p className="text-sm">Não foi possível ler a fila. Tente atualizar a página.</p>
      ) : s ? (
        <>
          <p className="text-sm text-muted-foreground">
            {s.active
              ? "Ativa: campanhas, follow-up e primeiro contato saem, respeitando rampa, chips, horário, opt-out e WhatsApp validado."
              : "Pausada: a EVA só responde a quem escreve. Não sai campanha, follow-up nem primeiro contato com lead novo."}{" "}
            Cobrança, lembrete de consulta, troca de número e avisos internos não são afetados.
          </p>
          {s.active && !s.effective ? (
            <p className="text-sm text-warning">
              Atenção: o envio de WhatsApp da plataforma está desligado ({s.effectMode ?? "—"}),
              então nada sai ainda.
            </p>
          ) : null}
          {s.changedAt ? (
            <p className="text-xs text-muted-foreground">
              Última mudança: {s.changedBy ?? "—"} em{" "}
              {new Date(s.changedAt).toLocaleString("pt-BR")}
            </p>
          ) : null}
          <AlertDialog>
            <AlertDialogTrigger asChild>
              <Button
                type="button"
                variant={s.active ? "outline" : "default"}
                disabled={set.isPending || !empresaId}
              >
                {s.active ? "Pausar a fila" : "Ativar a fila"}
              </Button>
            </AlertDialogTrigger>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>
                  {s.active ? "Pausar a fila de disparos?" : "Ativar a fila de disparos?"}
                </AlertDialogTitle>
                <AlertDialogDescription>
                  {s.active
                    ? "A EVA passa a só responder. Fica registrado quem pausou e quando."
                    : "Os disparos para leads passam a sair, dentro da rampa, dos chips e do horário. Fica registrado quem ativou e quando."}
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Cancelar</AlertDialogCancel>
                <AlertDialogAction onClick={() => change(!s.active)}>Confirmar</AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>
        </>
      ) : (
        <p className="text-sm text-muted-foreground">Carregando…</p>
      )}
    </GlassCard>
  );
}
