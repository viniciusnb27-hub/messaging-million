import { useEffect, useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ErrorDataState } from "@/components/eva/ds";
import {
  configureOfficialChannel,
  fetchOfficialOptions,
  fitVariables,
  OFFICIAL_VARIABLE_LABELS,
  OFFICIAL_VARIABLE_SOURCES,
  officialConfigProblem,
  type OfficialVariable,
  type OfficialVariableSource,
} from "@/lib/eva/campaigns/official-dispatch-client";

/**
 * Canal da campanha: chips (UAZAPI, padrão) ou WhatsApp oficial (contas BM via Messaging
 * Million). Só o dono, na Diretoria, e só com a campanha parada.
 */
export function CampaignOfficialChannelCard({
  campaignId,
  stopped,
}: {
  campaignId: string;
  stopped: boolean;
}) {
  const queryClient = useQueryClient();
  const queryKey = ["campaign-official-channel", campaignId];
  const query = useQuery({ queryKey, queryFn: () => fetchOfficialOptions(campaignId) });
  const options = query.data;

  const [official, setOfficial] = useState(false);
  const [templateId, setTemplateId] = useState<string | null>(null);
  const [variables, setVariables] = useState<OfficialVariable[]>([]);
  const [deviceIds, setDeviceIds] = useState<string[]>([]);
  const [reason, setReason] = useState("");

  useEffect(() => {
    if (!options) return;
    setOfficial(options.channel === "meta_official");
    setTemplateId(options.templateId);
    setVariables(options.variables);
    setDeviceIds(options.deviceIds ?? []);
  }, [options]);

  const template = useMemo(
    () => options?.templates.find((item) => item.id === templateId) ?? null,
    [options, templateId],
  );
  const numbersForTemplate = useMemo(
    () =>
      (options?.numbers ?? []).filter(
        (number) => template && number.wabaId === template.wabaId && number.bmKey,
      ),
    [options, template],
  );

  const save = useMutation({
    mutationFn: () =>
      configureOfficialChannel({
        campaignId,
        templateId: official ? templateId : null,
        variables: official ? variables : [],
        deviceIds: official ? deviceIds : [],
        reason,
      }),
    onSuccess: (next) => {
      queryClient.setQueryData(queryKey, next);
      setReason("");
      toast.success(
        next.channel === "meta_official"
          ? "Campanha vai pelo WhatsApp oficial."
          : "Campanha volta para os chips.",
      );
    },
    onError: (error) =>
      toast.error(error instanceof Error ? error.message : "Não foi possível salvar."),
  });

  if (query.isLoading) {
    return <GlassCard className="h-32 animate-pulse" as="div" />;
  }
  if (query.isError || !options) {
    return (
      <ErrorDataState
        title="Não foi possível carregar o canal da campanha"
        onRetry={() => void query.refetch()}
      />
    );
  }

  const editable = options.canManage && stopped;
  const problem = official
    ? officialConfigProblem({
        template,
        variables,
        numbers: options.numbers,
        selectedDeviceIds: deviceIds,
      })
    : null;
  const unchanged =
    official === (options.channel === "meta_official") &&
    (!official ||
      (templateId === options.templateId &&
        JSON.stringify(variables) === JSON.stringify(options.variables) &&
        JSON.stringify(deviceIds) === JSON.stringify(options.deviceIds ?? [])));

  const updateVariable = (index: number, next: OfficialVariable) =>
    setVariables((current) => current.map((item, position) => (position === index ? next : item)));

  return (
    <GlassCard className="space-y-4 p-4 sm:p-6">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h2 className="text-base font-semibold">Canal de envio</h2>
          <p className="text-sm text-muted-foreground">
            Chips (padrão) ou WhatsApp oficial das contas BM, pelo Messaging Million.
          </p>
        </div>
        <StatusBadge tone={options.channel === "meta_official" ? "success" : "neutral"}>
          {options.channel === "meta_official" ? "WhatsApp oficial" : "Chips"}
        </StatusBadge>
      </div>

      {!options.enabled ? (
        <p className="text-sm text-warning">
          Disparo oficial desligado para esta empresa. A campanha oficial fica pausada até a
          Diretoria ligar.
        </p>
      ) : null}
      {options.canManage && !stopped ? (
        <p className="text-sm text-muted-foreground">Pause a campanha para mudar o canal.</p>
      ) : null}

      <label
        htmlFor={`official-toggle-${campaignId}`}
        className="flex min-h-11 items-center gap-2 text-sm"
      >
        <Checkbox
          id={`official-toggle-${campaignId}`}
          checked={official}
          disabled={!editable}
          onCheckedChange={(checked) => setOfficial(checked === true)}
        />
        Enviar pelo WhatsApp oficial (template aprovado pela Meta)
      </label>

      {official ? (
        <div className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor={`official-template-${campaignId}`}>Template aprovado</Label>
            <Select
              value={templateId ?? undefined}
              disabled={!editable}
              onValueChange={(value) => {
                setTemplateId(value);
                const chosen = options.templates.find((item) => item.id === value);
                setVariables((current) => fitVariables(current, chosen?.variablesCount ?? 0));
                setDeviceIds([]);
              }}
            >
              <SelectTrigger id={`official-template-${campaignId}`} className="min-h-11">
                <SelectValue placeholder="Escolha o template" />
              </SelectTrigger>
              <SelectContent>
                {options.templates.map((item) => (
                  <SelectItem key={item.id} value={item.id}>
                    {item.name} ({item.language})
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {options.templates.length === 0 ? (
              <p className="text-sm text-muted-foreground">
                Nenhum template aprovado. Sincronize os templates em Integrações → WhatsApp oficial.
              </p>
            ) : null}
            {template?.bodyPreview ? (
              <p className="whitespace-pre-wrap rounded-lg bg-muted p-3 text-sm">
                {template.bodyPreview}
              </p>
            ) : null}
          </div>

          {variables.map((variable, index) => {
            const id = `official-var-${campaignId}-${index}`;
            const text = variable.source === "fixed" ? variable.value : variable.fallback;
            return (
              <div key={id} className="grid gap-2 sm:grid-cols-2">
                <div className="space-y-2">
                  <Label htmlFor={`${id}-source`}>{`Variável {{${index + 1}}}`}</Label>
                  <Select
                    value={variable.source}
                    disabled={!editable}
                    onValueChange={(value) => {
                      const source = value as OfficialVariableSource;
                      updateVariable(
                        index,
                        source === "fixed" ? { source, value: text } : { source, fallback: text },
                      );
                    }}
                  >
                    <SelectTrigger id={`${id}-source`} className="min-h-11">
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {OFFICIAL_VARIABLE_SOURCES.map((source) => (
                        <SelectItem key={source} value={source}>
                          {OFFICIAL_VARIABLE_LABELS[source]}
                        </SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
                <div className="space-y-2">
                  <Label htmlFor={`${id}-text`}>
                    {variable.source === "fixed" ? "Texto" : "Texto se faltar o dado"}
                  </Label>
                  <Input
                    id={`${id}-text`}
                    value={text}
                    maxLength={60}
                    disabled={!editable}
                    onChange={(event) =>
                      updateVariable(
                        index,
                        variable.source === "fixed"
                          ? { source: "fixed", value: event.target.value }
                          : { source: variable.source, fallback: event.target.value },
                      )
                    }
                  />
                </div>
              </div>
            );
          })}

          {template ? (
            <fieldset className="space-y-2">
              <legend className="text-sm font-medium">
                Números (nenhum marcado = todos os números de disparo desta conta)
              </legend>
              {numbersForTemplate.length === 0 ? (
                <p className="text-sm text-muted-foreground">
                  Nenhum número com a finalidade disparo e BM informada na conta deste template.
                </p>
              ) : (
                numbersForTemplate.map((number) => (
                  <label
                    key={number.deviceId}
                    htmlFor={`official-number-${number.deviceId}`}
                    className="flex min-h-11 items-center gap-2 text-sm"
                  >
                    <Checkbox
                      id={`official-number-${number.deviceId}`}
                      checked={deviceIds.includes(number.deviceId)}
                      disabled={!editable}
                      onCheckedChange={(checked) =>
                        setDeviceIds((current) =>
                          checked === true
                            ? [...current.filter((id) => id !== number.deviceId), number.deviceId]
                            : current.filter((id) => id !== number.deviceId),
                        )
                      }
                    />
                    {number.name} · {number.displayPhoneNumber ?? "telefone a confirmar"} · BM{" "}
                    {number.bmKey}
                  </label>
                ))
              )}
            </fieldset>
          ) : null}
        </div>
      ) : null}

      {editable && !unchanged ? (
        <div className="space-y-3">
          {problem ? <p className="text-sm text-warning">{problem}</p> : null}
          <div className="flex flex-wrap items-end gap-3">
            <div className="min-w-0 flex-1 space-y-2 sm:min-w-64">
              <Label htmlFor={`official-reason-${campaignId}`}>Motivo</Label>
              <Input
                id={`official-reason-${campaignId}`}
                value={reason}
                onChange={(event) => setReason(event.target.value)}
                placeholder="Ex.: campanha de dezembro pelo número oficial"
              />
            </div>
            <Button
              className="min-h-11"
              disabled={Boolean(problem) || !reason.trim() || save.isPending}
              onClick={() => save.mutate()}
            >
              Salvar canal
            </Button>
          </div>
        </div>
      ) : null}
    </GlassCard>
  );
}
