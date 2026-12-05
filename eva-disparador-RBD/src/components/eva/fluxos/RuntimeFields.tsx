import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import {
  AI_MODELS,
  MAX_TOKENS_MAX,
  MAX_TOKENS_MIN,
  type Runtime,
} from "@/lib/eva/agentes-unificados";

type Props = {
  value: Runtime;
  onChange: (next: Runtime) => void;
  /** A chave de voz da empresa está ligada? Sem ela o interruptor fica travado. */
  voiceAllowed: boolean;
  showAi: boolean;
  showVoice: boolean;
  idPrefix: string;
};

/** Modelo de IA econômico, teto de tokens e voz (ElevenLabs) de um agente ou robô. */
export function RuntimeFields({
  value,
  onChange,
  voiceAllowed,
  showAi,
  showVoice,
  idPrefix,
}: Props) {
  if (!showAi && !showVoice) {
    return (
      <p className="text-sm text-muted-foreground">
        Este robô usa textos prontos e não gasta IA nem voz.
      </p>
    );
  }
  return (
    <div className="space-y-4">
      {showAi ? (
        <div className="grid gap-4 sm:grid-cols-2">
          <div className="space-y-2">
            <Label htmlFor={`${idPrefix}-modelo`}>Modelo de IA</Label>
            <Select
              value={value.aiModel}
              onValueChange={(aiModel) => onChange({ ...value, aiModel })}
            >
              <SelectTrigger id={`${idPrefix}-modelo`}>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {AI_MODELS.map((m) => (
                  <SelectItem key={m.value} value={m.value}>
                    {m.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-2">
            <Label htmlFor={`${idPrefix}-tokens`}>Teto de tokens por resposta</Label>
            <Input
              id={`${idPrefix}-tokens`}
              type="number"
              inputMode="numeric"
              min={MAX_TOKENS_MIN}
              max={MAX_TOKENS_MAX}
              value={value.maxTokens}
              onChange={(e) =>
                onChange({
                  ...value,
                  maxTokens: Math.min(
                    MAX_TOKENS_MAX,
                    Math.max(MAX_TOKENS_MIN, Number(e.target.value) || MAX_TOKENS_MIN),
                  ),
                })
              }
            />
            <p className="text-xs text-muted-foreground">
              Entre {MAX_TOKENS_MIN} e {MAX_TOKENS_MAX}. Menor é mais barato.
            </p>
          </div>
        </div>
      ) : null}
      {showVoice ? (
        <div className="flex items-start justify-between gap-4 rounded-xl border border-border/60 p-3">
          <div className="space-y-1">
            <Label htmlFor={`${idPrefix}-voz`}>Responder também em voz (ElevenLabs)</Label>
            <p className="text-xs text-muted-foreground">
              {voiceAllowed
                ? "Quando ligado, as respostas podem sair como áudio."
                : "A voz ainda não foi liberada para a empresa. A Diretoria libera em Chaves."}
            </p>
          </div>
          <Switch
            id={`${idPrefix}-voz`}
            checked={value.voiceEnabled}
            disabled={!voiceAllowed}
            onCheckedChange={(voiceEnabled) => onChange({ ...value, voiceEnabled })}
            aria-label="Responder também em voz"
          />
        </div>
      ) : null}
    </div>
  );
}
