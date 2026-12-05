import { useCallback, useEffect, useState } from "react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { formatChipPhone } from "@/lib/inboxPresentation";
import {
  CHIP_POOL_STAGE_LABELS,
  CHIP_POOL_STAGE_TONE,
  configureChipPool,
  fetchChipPoolOverview,
  nextChipPoolStages,
  setChipPoolStage,
  validateChipPoolSettings,
  type ChipPoolChip,
  type ChipPoolOverview,
  type ChipPoolSettings,
  type ChipPoolStage,
} from "@/lib/eva/chip-pool-client";
import { describeError } from "@/lib/eva/conversation-errors";

const toneClass: Record<string, string> = {
  neutral: "bg-muted text-muted-foreground",
  warning: "bg-warning/15 text-warning",
  success: "bg-success/15 text-success",
  danger: "bg-destructive/15 text-destructive",
};

const NUMBER_FIELDS: Array<{ key: keyof ChipPoolSettings; label: string; hint: string }> = [
  { key: "dailyLimit", label: "Cota diária por chip", hint: "mensagens por dia (padrão 200)" },
  { key: "rampDailyLimit", label: "Cota na rampa", hint: "chip novo em rampa (padrão 50)" },
  { key: "otpPct", label: "Reserva de OTP (%)", hint: "padrão 20%" },
  { key: "replyMinPct", label: "Piso de respostas (%)", hint: "padrão 30%, prioridade" },
  { key: "blastMaxPct", label: "Teto de disparo (%)", hint: "padrão 50%" },
  {
    key: "otpSpillHour",
    label: "OTP livre vira resposta às",
    hint: "hora de São Paulo (padrão 20h)",
  },
];

const SWITCH_FIELDS: Array<{ key: "otpEnabled" | "replyEnabled" | "blastEnabled"; label: string }> =
  [
    { key: "otpEnabled", label: "OTP" },
    { key: "replyEnabled", label: "Respostas" },
    { key: "blastEnabled", label: "Disparo" },
  ];

function ChipRow({
  chip,
  canManage,
  onStage,
  busy,
}: {
  chip: ChipPoolChip;
  canManage: boolean;
  onStage: (chip: ChipPoolChip, stage: ChipPoolStage) => void;
  busy: boolean;
}) {
  const stage = chip.capacity.stage ?? "ativo";
  const used = chip.capacity.used;
  const remaining = chip.capacity.remaining;
  return (
    <div className="flex flex-wrap items-center justify-between gap-3 rounded-lg border p-3">
      <div className="space-y-1">
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-medium">{chip.name ?? "Chip sem nome"}</span>
          <Badge className={toneClass[CHIP_POOL_STAGE_TONE[stage]]}>
            {CHIP_POOL_STAGE_LABELS[stage]}
          </Badge>
          {chip.capacity.connected ? null : <Badge className={toneClass.danger}>Fora do ar</Badge>}
          {chip.phoneNumber ? (
            <span className="text-xs text-muted-foreground">
              {formatChipPhone(chip.phoneNumber)}
            </span>
          ) : null}
        </div>
        <p className="text-xs text-muted-foreground">
          Hoje: {used?.total ?? 0} de {chip.capacity.limit ?? 0} · OTP {used?.otp ?? 0} · respostas{" "}
          {used?.reply ?? 0} · disparo {used?.blast ?? 0}
        </p>
        <p className="text-xs text-muted-foreground">
          Ainda cabe: OTP {remaining?.otp ?? 0} · respostas {remaining?.reply ?? 0} · disparo{" "}
          {remaining?.blast ?? 0}
        </p>
      </div>
      {canManage && nextChipPoolStages(stage).length > 0 ? (
        <Select
          value=""
          onValueChange={(value) => onStage(chip, value as ChipPoolStage)}
          disabled={busy}
        >
          <SelectTrigger className="w-44" aria-label={`Mudar etapa de ${chip.name ?? "chip"}`}>
            <SelectValue placeholder="Mudar etapa" />
          </SelectTrigger>
          <SelectContent>
            {nextChipPoolStages(stage).map((next) => (
              <SelectItem key={next} value={next}>
                {CHIP_POOL_STAGE_LABELS[next]}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      ) : null}
    </div>
  );
}

/** Grupo de chips da EVA no plano de chips do C-Level. */
export function ChipPoolCard({
  empresaId,
  showChips = true,
}: {
  empresaId: string;
  /** A tela Chips já lista cada chip; lá o cartão mostra só as cotas. */
  showChips?: boolean;
}) {
  const [overview, setOverview] = useState<ChipPoolOverview | null>(null);
  const [form, setForm] = useState<ChipPoolSettings | null>(null);
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [busyDevice, setBusyDevice] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const data = await fetchChipPoolOverview(empresaId);
      setOverview(data);
      setForm(data.settings);
      setError(null);
    } catch (loadError) {
      setError(describeError(loadError, "Não foi possível ler o grupo de chips."));
    }
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  if (error) {
    return (
      <Card>
        <CardHeader>
          <CardTitle>Cotas de envio por chip</CardTitle>
        </CardHeader>
        <CardContent>
          <p className="text-sm text-muted-foreground">{error}</p>
        </CardContent>
      </Card>
    );
  }
  if (!overview || !form) return null;

  const canManage = overview.ownerCanManage;

  const save = async () => {
    const problem = validateChipPoolSettings(form);
    if (problem) return toast.error(problem);
    if (!reason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setSaving(true);
    try {
      const next = await configureChipPool(empresaId, form, reason.trim());
      setOverview(next);
      setForm(next.settings);
      setReason("");
      toast.success("Grupo de chips atualizado.");
    } catch (saveError) {
      toast.error(describeError(saveError, "Não foi possível salvar."));
    } finally {
      setSaving(false);
    }
  };

  const changeStage = async (chip: ChipPoolChip, stage: ChipPoolStage) => {
    const stageReason = window.prompt(
      `Motivo para passar ${chip.name ?? "o chip"} para ${CHIP_POOL_STAGE_LABELS[stage]}:`,
    );
    if (!stageReason?.trim()) return;
    setBusyDevice(chip.deviceId);
    try {
      await setChipPoolStage({
        empresaId,
        deviceId: chip.deviceId,
        stage,
        dailyLimitOverride: null,
        reason: stageReason.trim(),
      });
      await load();
      toast.success("Etapa do chip atualizada.");
    } catch (stageError) {
      toast.error(describeError(stageError, "Não foi possível mudar."));
    } finally {
      setBusyDevice(null);
    }
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center justify-between gap-4">
          <span>Cotas de envio por chip</span>
          <Badge className={toneClass[overview.enabled ? "success" : "neutral"]}>
            {overview.enabled ? "Ligado" : "Desligado"}
          </Badge>
        </CardTitle>
      </CardHeader>
      <CardContent className="space-y-4">
        <p className="text-sm text-muted-foreground">
          Todo chip conectado da empresa entra no grupo. A cota de cada chip é dividida: OTP tem
          reserva, respostas têm prioridade e o disparo tem teto. A reserva de OTP que sobrar vira
          resposta depois do horário marcado, nunca disparo.
          {overview.enabled
            ? ""
            : " Enquanto estiver desligado, as cotas só aparecem aqui e nada muda."}
        </p>
        <div className="grid gap-4 md:grid-cols-3">
          {NUMBER_FIELDS.map((field) => (
            <div key={field.key} className="space-y-2">
              <Label htmlFor={`chip-pool-${field.key}`}>{field.label}</Label>
              <Input
                id={`chip-pool-${field.key}`}
                type="number"
                inputMode="numeric"
                value={String(form[field.key])}
                disabled={!canManage}
                onChange={(event) => setForm({ ...form, [field.key]: Number(event.target.value) })}
              />
              <p className="text-xs text-muted-foreground">{field.hint}</p>
            </div>
          ))}
        </div>
        <div className="flex flex-wrap gap-6">
          {SWITCH_FIELDS.map((field) => (
            <div key={field.key} className="flex items-center gap-2">
              <Switch
                id={`chip-pool-${field.key}`}
                checked={form[field.key]}
                disabled={!canManage}
                onCheckedChange={(checked) => setForm({ ...form, [field.key]: checked })}
              />
              <Label htmlFor={`chip-pool-${field.key}`}>{field.label} ligado</Label>
            </div>
          ))}
        </div>
        {canManage ? (
          <div className="flex flex-wrap items-end gap-3">
            <div className="min-w-64 flex-1 space-y-2">
              <Label htmlFor="chip-pool-reason">Motivo</Label>
              <Input
                id="chip-pool-reason"
                value={reason}
                onChange={(event) => setReason(event.target.value)}
                placeholder="Ex.: pausar disparo durante o lançamento"
              />
            </div>
            <Button onClick={() => void save()} disabled={saving}>
              Salvar grupo
            </Button>
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">
            Só o dono ou a Diretoria altera as cotas. Você pode acompanhar os números.
          </p>
        )}
        <div className="space-y-3" hidden={!showChips}>
          {(overview.chips ?? []).length === 0 ? (
            <p className="text-sm text-muted-foreground">Nenhum chip ligado a esta empresa.</p>
          ) : (
            (overview.chips ?? []).map((chip) => (
              <ChipRow
                key={chip.deviceId}
                chip={chip}
                canManage={canManage}
                busy={busyDevice === chip.deviceId}
                onStage={(target, stage) => void changeStage(target, stage)}
              />
            ))
          )}
        </div>
      </CardContent>
    </Card>
  );
}
