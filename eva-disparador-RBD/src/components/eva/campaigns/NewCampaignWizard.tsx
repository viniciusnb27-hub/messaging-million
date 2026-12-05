import { useEffect, useMemo, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import Papa from "papaparse";
import {
  ArrowLeft,
  ArrowRight,
  Check,
  Database,
  FileSpreadsheet,
  Package,
  Plus,
  Smartphone,
  Trash2,
  X,
} from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard } from "@/components/eva";
import { cn } from "@/lib/utils";
import {
  archiveCampaign,
  createDraftCampaign,
  fetchProductAgents,
  saveAgentMessages,
  type ProductAgent,
} from "@/lib/eva/campaigns/campaign-actions-client";
import {
  MAX_MESSAGE_LENGTH,
  MAX_VARIATIONS,
  PACE_OPTIONS,
  WEEKDAYS,
  WIZARD_STEPS,
  cleanVariations,
  defaultCampaignName,
  estimateDaily,
  estimateDays,
  paceByKey,
  parseContactRows,
  productLabel,
  OPENING_MAX_CHARS,
  openingPreview,
  saoPauloToIso,
  SEND_WINDOW_MAX,
  SEND_WINDOW_MIN,
  validWindow,
  variationLetter,
  type PaceKey,
  type ParsedList,
} from "@/lib/eva/campaigns/campaign-wizard";
import { explainCampaignActionError, formatCount } from "@/lib/eva/campaigns/campaign-home";
import {
  describeExclusions,
  explainMeiAudienceError,
  fetchMeiAudienceEnabled,
  importMeiAudience,
  type MeiAudienceSummary,
} from "@/lib/eva/campaigns/campaign-audience-client";
import { affinityProductFor } from "@/lib/eva/lead-vault/affinity-products";
import { CampaignLaunchReview } from "./CampaignLaunchReview";
import { WhatsAppBubble } from "./WhatsAppBubble";

function todayInSaoPaulo(): string {
  return new Date(Date.now() - 3 * 3600_000).toISOString().slice(0, 10);
}

/** Nova campanha em 5 passos: Produto → Público → Mensagem → Envio → Revisar e iniciar. */
export function NewCampaignWizard({
  empresaId,
  userId,
  onClose,
  onFinished,
}: {
  empresaId: string;
  userId: string;
  onClose: () => void;
  onFinished: (campaignId: string) => void;
}) {
  const queryClient = useQueryClient();
  const [step, setStep] = useState(0);
  const [agentId, setAgentId] = useState("");
  const [name, setName] = useState("");
  const [nameTouched, setNameTouched] = useState(false);
  const [list, setList] = useState<ParsedList | null>(null);
  const [fileName, setFileName] = useState("");
  const [source, setSource] = useState<"sheet" | "base">("sheet");
  const [meiUf, setMeiUf] = useState("PR");
  const [meiCity, setMeiCity] = useState("Curitiba");
  const [meiPersonType, setMeiPersonType] = useState<"" | "mei" | "empresa">("");
  const [meiCnae, setMeiCnae] = useState("");
  const [meiPilot, setMeiPilot] = useState(false);
  const [meiQuantity, setMeiQuantity] = useState(200);
  const [meiResult, setMeiResult] = useState<MeiAudienceSummary | null>(null);
  const [busyLabel, setBusyLabel] = useState("Salvando…");
  const runKey = useRef(`run${Date.now().toString(36)}${Math.random().toString(36).slice(2, 10)}`);
  const [messages, setMessages] = useState<string[]>([]);
  const [messagesDirty, setMessagesDirty] = useState(false);
  const [pace, setPace] = useState<PaceKey>("normal");
  const [windowStart, setWindowStart] = useState("09:00");
  const [windowEnd, setWindowEnd] = useState("18:00");
  const [weekdays, setWeekdays] = useState<number[]>([1, 2, 3, 4, 5]);
  const [startMode, setStartMode] = useState<"now" | "scheduled">("now");
  const [startDate, setStartDate] = useState(todayInSaoPaulo());
  const [startTime, setStartTime] = useState("09:00");
  const [busy, setBusy] = useState(false);
  const [draft, setDraft] = useState<{ id: string; key: string } | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);

  const agents = useQuery({
    queryKey: ["eva", "campaign-product-agents", empresaId],
    queryFn: () => fetchProductAgents(empresaId),
  });
  const baseEnabled = useQuery({
    queryKey: ["eva", "mei-audience-enabled"],
    queryFn: fetchMeiAudienceEnabled,
    staleTime: 60_000,
  });
  const agent: ProductAgent | undefined = agents.data?.find((item) => item.agentId === agentId);
  const label = agent ? productLabel(agent.productName, agent.productKey) : "";
  const pilotEligible = affinityProductFor(agent?.productKey) === "mobimedical";

  // Um produto só: já vem escolhido.
  useEffect(() => {
    if (!agentId && agents.data?.length === 1) setAgentId(agents.data[0].agentId);
  }, [agents.data, agentId]);
  useEffect(() => {
    if (!agent) return;
    setMeiPilot(false);
    if (!nameTouched) setName(defaultCampaignName(label));
    setMessages(agent.messages.length ? agent.messages.slice(0, MAX_VARIATIONS) : [""]);
    setMessagesDirty(false);
  }, [agent?.agentId]); // eslint-disable-line react-hooks/exhaustive-deps

  const connectedChips = agent?.chips.filter((chip) => chip.connected) ?? [];
  const intervalSeconds = paceByKey(pace).intervalSeconds;
  const perDay = estimateDaily({
    intervalSeconds,
    chips: connectedChips.length,
    windowStart,
    windowEnd,
    dailyLimits: connectedChips.map((chip) => chip.dailyLimit),
  });
  const fromBase = source === "base";
  const audienceCount = fromBase ? meiQuantity : (list?.valid ?? 0);
  const days = estimateDays(audienceCount, perDay);
  const scheduledAt = startMode === "scheduled" ? saoPauloToIso(startDate, startTime) : null;
  const cleanMessages = cleanVariations(messages);

  const stepValid = [
    Boolean(agent) && name.trim().length >= 3 && name.trim().length <= 160,
    fromBase
      ? baseEnabled.data === true &&
        (!meiPilot || pilotEligible) &&
        (meiPilot || /^[A-Za-z]{2}$/.test(meiUf.trim())) &&
        Number.isInteger(meiQuantity) &&
        meiQuantity >= 1 &&
        meiQuantity <= 1000
      : (list?.valid ?? 0) > 0,
    cleanMessages.length > 0 &&
      cleanMessages.every(
        (message) =>
          message.length <= MAX_MESSAGE_LENGTH &&
          !openingPreview(message, {
            agentName: agent?.personaName,
            companyName: agent?.companyName,
          }).issues.includes("too_long"),
      ),
    validWindow(windowStart, windowEnd) &&
      weekdays.length > 0 &&
      (startMode === "now" ||
        (scheduledAt !== null && new Date(scheduledAt).getTime() > Date.now())),
    true,
  ];

  // O que define o rascunho: se mudar, o rascunho anterior é arquivado e outro é criado.
  const draftKey = useMemo(
    () =>
      JSON.stringify({
        agentId,
        name: name.trim(),
        source,
        base: fromBase
          ? meiPilot
            ? ["curitiba_porto_alegre", meiQuantity]
            : [meiUf.trim().toUpperCase(), meiCity.trim(), meiCnae, meiPersonType, meiQuantity]
          : null,
        list: fromBase ? null : list?.contacts.map((contact) => contact.formatted),
        intervalSeconds,
        windowStart,
        windowEnd,
        weekdays,
        scheduledAt,
      }),
    [
      agentId,
      name,
      list,
      source,
      meiUf,
      meiCity,
      meiCnae,
      meiPersonType,
      meiPilot,
      meiQuantity,
      fromBase,
      intervalSeconds,
      windowStart,
      windowEnd,
      weekdays,
      scheduledAt,
    ],
  );

  const handleFile = (file: File | undefined) => {
    if (!file) return;
    const ext = file.name.split(".").pop()?.toLowerCase();
    const done = (rows: Array<Record<string, unknown>>) => {
      const parsed = parseContactRows(rows);
      setList(parsed);
      setFileName(file.name);
      if (parsed.valid === 0) toast.error("Nenhum WhatsApp válido nessa planilha.");
    };
    if (ext === "csv") {
      Papa.parse<Record<string, unknown>>(file, {
        header: true,
        skipEmptyLines: true,
        complete: (result) => done(result.data),
      });
    } else if (ext === "xls" || ext === "xlsx") {
      const reader = new FileReader();
      reader.onload = async (event) => {
        // xlsx é pesado: só baixa quando alguém sobe uma planilha XLS/XLSX.
        const XLSX = await import("xlsx");
        const workbook = XLSX.read(event.target?.result, { type: "binary" });
        const sheet = workbook.Sheets[workbook.SheetNames[0]];
        done(XLSX.utils.sheet_to_json(sheet) as Array<Record<string, unknown>>);
      };
      reader.readAsBinaryString(file);
    } else {
      toast.error("Use uma planilha CSV ou Excel (XLS, XLSX).");
    }
  };

  const goNext = async () => {
    if (!stepValid[step] || busy) return;
    if (step === 2 && messagesDirty && agent) {
      setBusy(true);
      try {
        await saveAgentMessages(agent.agentId, cleanMessages);
        setMessagesDirty(false);
        void queryClient.invalidateQueries({
          queryKey: ["eva", "campaign-product-agents", empresaId],
        });
      } catch (error) {
        toast.error(
          (error as { code?: string } | null)?.code === "agent_config_not_saved"
            ? (error as Error).message
            : "Não foi possível salvar a mensagem. Tente de novo.",
        );
        setBusy(false);
        return;
      }
      setBusy(false);
    }
    if (step === 3 && agent && (list || fromBase)) {
      if (!draft || draft.key !== draftKey) {
        setBusyLabel(fromBase ? "Buscando contatos…" : "Salvando…");
        setBusy(true);
        try {
          if (draft) {
            await archiveCampaign({
              campaignId: draft.id,
              kind: "whatsapp",
              reason: "Rascunho refeito no assistente de campanhas",
            }).catch(() => undefined);
          }
          const id = await createDraftCampaign({
            userId,
            empresaId,
            agentId: agent.agentId,
            name,
            productKey: agent.productKey,
            contacts: fromBase ? [] : (list?.contacts ?? []),
            intervalSeconds,
            windowStart,
            windowEnd,
            weekdays,
            scheduledAt,
            deviceId: connectedChips[0]?.deviceId ?? agent.chips[0]?.deviceId ?? null,
          });
          if (fromBase) {
            // A lista vem da Base de Leads: o servidor busca no Cofre e o banco tira
            // quem pediu para sair, clientes, cancelados e repetidos antes de qualquer contato entrar.
            let summary: MeiAudienceSummary;
            try {
              summary = await importMeiAudience({
                campaignId: id,
                runKey: runKey.current,
                quantity: meiQuantity,
                filters: meiPilot
                  ? { uf: "", city: "", cnae: "" }
                  : {
                      uf: meiUf.trim().toUpperCase(),
                      city: meiCity.trim(),
                      cnae: meiCnae,
                      ...(meiPersonType ? { personType: meiPersonType } : {}),
                    },
                product: affinityProductFor(agent.productKey),
                ...(meiPilot ? { pilot: "curitiba_porto_alegre" } : {}),
              });
            } catch (importError) {
              await archiveCampaign({
                campaignId: id,
                kind: "whatsapp",
                reason: "Público da Base de Leads não foi importado",
              }).catch(() => undefined);
              toast.error(explainMeiAudienceError(importError));
              setBusy(false);
              return;
            }
            if (summary.inserted === 0) {
              await archiveCampaign({
                campaignId: id,
                kind: "whatsapp",
                reason: "Nenhum contato novo atendia ao público escolhido",
              }).catch(() => undefined);
              toast.error(
                "Nenhum contato novo atende a esse público. Mude a cidade ou a atividade.",
              );
              setBusy(false);
              return;
            }
            setMeiResult(summary);
          }
          setDraft({ id, key: draftKey });
          void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns"] });
        } catch (error) {
          toast.error(explainCampaignActionError(error));
          setBusy(false);
          return;
        }
        setBusy(false);
      }
    }
    setStep((current) => Math.min(current + 1, WIZARD_STEPS.length - 1));
  };

  const current = WIZARD_STEPS[step];

  return (
    <div className="mx-auto max-w-3xl space-y-4 pb-8">
      <div className="flex items-center justify-between gap-3">
        <div className="min-w-0">
          <p className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
            Nova campanha · passo {step + 1} de {WIZARD_STEPS.length}
          </p>
          <h1 className="truncate text-2xl font-semibold">{current.title}</h1>
        </div>
        <Button variant="ghost" size="icon" onClick={onClose} aria-label="Fechar o assistente">
          <X className="h-5 w-5" />
        </Button>
      </div>

      <ol className="grid grid-cols-2 gap-1.5 sm:grid-cols-3 xl:grid-cols-5" aria-label="Passos">
        {WIZARD_STEPS.map((item, index) => (
          <li key={item.key} className="space-y-1">
            <div className={cn("h-1.5 rounded-full", index <= step ? "bg-primary" : "bg-muted")} />
            <span
              className={cn(
                "hidden text-[11px] sm:block",
                index === step ? "font-semibold text-foreground" : "text-muted-foreground",
              )}
            >
              {item.title}
            </span>
          </li>
        ))}
      </ol>

      <GlassCard className="space-y-5 p-4 sm:p-6">
        {current.key === "product" ? (
          <div className="space-y-4">
            <p className="text-sm text-muted-foreground">O que esta campanha vai vender?</p>
            {agents.isLoading ? (
              <p className="text-sm text-muted-foreground">Carregando produtos…</p>
            ) : (agents.data ?? []).length === 0 ? (
              <p className="text-sm text-muted-foreground">
                Nenhum produto com atendente de vendas ligado nesta empresa. Ligue um atendente em
                Atendimento e volte aqui.
              </p>
            ) : (
              <div className="grid gap-3 sm:grid-cols-2">
                {(agents.data ?? []).map((item) => {
                  const selected = item.agentId === agentId;
                  const online = item.chips.filter((chip) => chip.connected).length;
                  return (
                    <button
                      key={item.agentId}
                      type="button"
                      onClick={() => setAgentId(item.agentId)}
                      aria-pressed={selected}
                      className={cn(
                        "flex items-start gap-3 rounded-2xl border p-4 text-left transition-colors",
                        selected
                          ? "border-primary bg-primary/5"
                          : "border-border/60 hover:border-primary/40",
                      )}
                    >
                      <Package className="mt-0.5 h-5 w-5 shrink-0 text-primary" aria-hidden />
                      <span className="min-w-0 flex-1">
                        <span className="block font-semibold">
                          {productLabel(item.productName, item.productKey)}
                        </span>
                        <span className="block text-xs text-muted-foreground">
                          {item.agentName} · {online} número(s) conectado(s)
                        </span>
                      </span>
                      {selected ? <Check className="h-5 w-5 text-primary" aria-hidden /> : null}
                    </button>
                  );
                })}
              </div>
            )}
            <div className="space-y-2">
              <Label htmlFor="campaign-name">Nome da campanha</Label>
              <Input
                id="campaign-name"
                value={name}
                maxLength={160}
                onChange={(event) => {
                  setName(event.target.value);
                  setNameTouched(true);
                }}
                placeholder="Ex.: MobiMedical · Curitiba · novembro"
              />
            </div>
          </div>
        ) : null}

        {current.key === "audience" ? (
          <div className="space-y-4">
            <div
              className="grid grid-cols-2 gap-2"
              role="group"
              aria-label="De onde vêm os contatos"
            >
              {(
                [
                  ["sheet", "Planilha", FileSpreadsheet],
                  ["base", "Base de Leads: contatos com WhatsApp confirmado", Database],
                ] as const
              ).map(([key, title, Icon]) => (
                <button
                  key={key}
                  type="button"
                  aria-pressed={source === key}
                  onClick={() => setSource(key)}
                  data-testid={`audience-source-${key}`}
                  className={cn(
                    "flex items-center gap-2 rounded-2xl border p-3 text-left text-sm font-medium",
                    source === key ? "border-primary bg-primary/5" : "border-border/60",
                  )}
                >
                  <Icon className="h-4 w-4 shrink-0 text-primary" aria-hidden />
                  {title}
                </button>
              ))}
            </div>
            {fromBase ? (
              <div className="space-y-4" data-testid="audience-base">
                <p className="text-sm text-muted-foreground">
                  MEIs da Receita Federal com celular válido. Já saem sozinhos: quem pediu para não
                  receber, clientes, cancelados, repetidos e números que não são celular.
                </p>
                {baseEnabled.isLoading ? (
                  <p className="text-sm text-muted-foreground">
                    Verificando se a Base de Leads está ligada…
                  </p>
                ) : baseEnabled.data !== true ? (
                  <p
                    className="rounded-2xl bg-muted/50 p-3 text-sm"
                    data-testid="audience-base-off"
                  >
                    A Base de Leads ainda não está ligada neste ambiente (ou só a Diretoria usa).
                    Enquanto isso, use a planilha.
                  </p>
                ) : null}
                {pilotEligible ? (
                  <div className="space-y-2">
                    <p id="mei-pilot-label" className="text-sm font-medium">
                      Público do piloto
                    </p>
                    <button
                      type="button"
                      aria-pressed={meiPilot}
                      aria-describedby="mei-pilot-label"
                      data-testid="audience-base-pilot"
                      onClick={() => setMeiPilot((selected) => !selected)}
                      className={cn(
                        "w-full rounded-2xl border p-3 text-left text-sm",
                        meiPilot ? "border-primary bg-primary/5" : "border-border/60",
                      )}
                    >
                      <span className="font-medium">Curitiba e Porto Alegre</span>
                      <span className="mt-1 block text-muted-foreground">
                        Fila do piloto nas duas regiões metropolitanas: quatro segmentos com nota 75
                        ou mais.
                      </span>
                    </button>
                  </div>
                ) : null}
                {meiPilot ? (
                  <p className="rounded-2xl bg-muted/50 p-3 text-sm text-muted-foreground">
                    O público vem da fila já montada. A seleção não liga a checagem nem envia
                    mensagens; a campanha continua em rascunho para revisão.
                  </p>
                ) : (
                  <div className="grid gap-3 sm:grid-cols-4">
                    <div className="space-y-1">
                      <Label htmlFor="mei-tipo">Tipo</Label>
                      <select
                        id="mei-tipo"
                        className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
                        value={meiPersonType}
                        onChange={(event) =>
                          setMeiPersonType(event.target.value as "" | "mei" | "empresa")
                        }
                      >
                        <option value="">Empresas e MEI</option>
                        <option value="mei">Só MEI</option>
                        <option value="empresa">Só empresas</option>
                      </select>
                    </div>
                    <div className="space-y-1">
                      <Label htmlFor="mei-uf">Estado (UF)</Label>
                      <Input
                        id="mei-uf"
                        value={meiUf}
                        maxLength={2}
                        placeholder="PR"
                        onChange={(event) => setMeiUf(event.target.value.toUpperCase())}
                      />
                    </div>
                    <div className="space-y-1">
                      <Label htmlFor="mei-city">Cidade (opcional)</Label>
                      <Input
                        id="mei-city"
                        value={meiCity}
                        maxLength={80}
                        placeholder="Curitiba"
                        onChange={(event) => setMeiCity(event.target.value)}
                      />
                    </div>
                    <div className="space-y-1">
                      <Label htmlFor="mei-cnae">Atividade, código CNAE (opcional)</Label>
                      <Input
                        id="mei-cnae"
                        value={meiCnae}
                        maxLength={10}
                        inputMode="numeric"
                        placeholder="5611201"
                        onChange={(event) => setMeiCnae(event.target.value.replace(/\D/g, ""))}
                      />
                    </div>
                  </div>
                )}
                <div className="space-y-1">
                  <Label htmlFor="mei-quantity">Quantos contatos (até 1.000 por vez)</Label>
                  <Input
                    id="mei-quantity"
                    type="number"
                    min={1}
                    max={1000}
                    value={meiQuantity}
                    onChange={(event) =>
                      setMeiQuantity(Math.trunc(Number(event.target.value)) || 0)
                    }
                  />
                </div>
              </div>
            ) : (
              <p className="text-sm text-muted-foreground">
                Envie a planilha com os contatos (colunas de nome e telefone). Repetidos e números
                inválidos saem sozinhos; quem pediu para não receber fica de fora no envio.
              </p>
            )}
            <input
              ref={fileInput}
              type="file"
              accept=".csv,.xls,.xlsx"
              className="hidden"
              data-testid="audience-file"
              onChange={(event) => {
                handleFile(event.target.files?.[0]);
                event.target.value = "";
              }}
            />
            {fromBase ? null : (
              <button
                type="button"
                onClick={() => fileInput.current?.click()}
                className="flex w-full flex-col items-center gap-2 rounded-2xl border border-dashed border-border p-6 text-center hover:bg-muted/40"
              >
                <FileSpreadsheet className="h-8 w-8 text-primary" aria-hidden />
                <span className="font-medium">
                  {fileName ? "Trocar planilha" : "Escolher planilha"}
                </span>
                <span className="text-xs text-muted-foreground">CSV, XLS ou XLSX</span>
              </button>
            )}
            {!fromBase && list ? (
              <div className="grid grid-cols-3 gap-2 text-center" data-testid="audience-counts">
                <div className="rounded-xl border border-border/60 p-3">
                  <p className="text-xl font-semibold">{formatCount(list.valid)}</p>
                  <p className="text-xs text-muted-foreground">contatos</p>
                </div>
                <div className="rounded-xl border border-border/60 p-3">
                  <p className="text-xl font-semibold">{formatCount(list.duplicates)}</p>
                  <p className="text-xs text-muted-foreground">repetidos</p>
                </div>
                <div className="rounded-xl border border-border/60 p-3">
                  <p className="text-xl font-semibold">{formatCount(list.invalid)}</p>
                  <p className="text-xs text-muted-foreground">sem WhatsApp válido</p>
                </div>
              </div>
            ) : null}
            {!fromBase && fileName ? (
              <p className="truncate text-xs text-muted-foreground">{fileName}</p>
            ) : null}
          </div>
        ) : null}

        {current.key === "message" ? (
          <div className="space-y-4">
            <p className="text-sm text-muted-foreground">
              A primeira mensagem que o contato recebe. Com mais de uma versão, cada contato recebe
              uma delas, sorteada. Use {"{{nome_contato}}"} para o nome.
            </p>
            {messages.map((message, index) => (
              <div key={index} className="space-y-2">
                <div className="flex items-center justify-between">
                  <Label htmlFor={`message-${index}`}>
                    {messages.length > 1 ? `Versão ${variationLetter(index)}` : "Mensagem"}
                  </Label>
                  {messages.length > 1 ? (
                    <Button
                      variant="ghost"
                      size="sm"
                      onClick={() => {
                        setMessages(messages.filter((_, i) => i !== index));
                        setMessagesDirty(true);
                      }}
                      aria-label={`Tirar a versão ${variationLetter(index)}`}
                    >
                      <Trash2 className="h-4 w-4" />
                    </Button>
                  ) : null}
                </div>
                <Textarea
                  id={`message-${index}`}
                  rows={4}
                  maxLength={MAX_MESSAGE_LENGTH}
                  value={message}
                  onChange={(event) => {
                    const next = [...messages];
                    next[index] = event.target.value;
                    setMessages(next);
                    setMessagesDirty(true);
                  }}
                />
                {message.trim() ? (
                  <OpeningPreview
                    message={message}
                    agentName={agent?.personaName}
                    companyName={agent?.companyName}
                  />
                ) : null}
              </div>
            ))}
            {messages.length < MAX_VARIATIONS ? (
              <Button
                variant="outline"
                className="w-full sm:w-auto"
                onClick={() => setMessages([...messages, ""])}
              >
                <Plus className="mr-2 h-4 w-4" /> Adicionar versão{" "}
                {variationLetter(messages.length)}
              </Button>
            ) : null}
            {messagesDirty ? (
              <p className="text-xs text-muted-foreground">
                Ao continuar, a mensagem fica salva para as próximas campanhas de {label}.
              </p>
            ) : null}
          </div>
        ) : null}

        {current.key === "sending" ? (
          <div className="space-y-5">
            <div className="flex items-start gap-3 rounded-2xl border border-border/60 p-4">
              <Smartphone className="mt-0.5 h-5 w-5 shrink-0 text-primary" aria-hidden />
              <div className="text-sm">
                <p className="font-medium">
                  {connectedChips.length} número(s) de WhatsApp conectado(s)
                </p>
                <p className="text-muted-foreground">
                  A Eva reveza os números sozinha e respeita o limite diário de cada um.
                </p>
              </div>
            </div>

            <fieldset className="space-y-2">
              <legend className="text-sm font-medium">Ritmo</legend>
              <div className="grid gap-2 sm:grid-cols-3">
                {PACE_OPTIONS.map((option) => (
                  <button
                    key={option.key}
                    type="button"
                    aria-pressed={pace === option.key}
                    onClick={() => setPace(option.key)}
                    className={cn(
                      "rounded-2xl border p-3 text-left",
                      pace === option.key ? "border-primary bg-primary/5" : "border-border/60",
                    )}
                  >
                    <span className="block font-semibold">{option.label}</span>
                    <span className="block text-xs text-muted-foreground">{option.hint}</span>
                  </button>
                ))}
              </div>
            </fieldset>

            <fieldset className="space-y-2">
              <legend className="text-sm font-medium">Horário de envio (Brasília)</legend>
              <div className="grid grid-cols-2 gap-3">
                <div className="space-y-1">
                  <Label htmlFor="window-start" className="text-xs text-muted-foreground">
                    Das
                  </Label>
                  <Input
                    id="window-start"
                    type="time"
                    min={SEND_WINDOW_MIN}
                    max={SEND_WINDOW_MAX}
                    value={windowStart}
                    onChange={(event) => setWindowStart(event.target.value)}
                  />
                </div>
                <div className="space-y-1">
                  <Label htmlFor="window-end" className="text-xs text-muted-foreground">
                    Até
                  </Label>
                  <Input
                    id="window-end"
                    type="time"
                    min={SEND_WINDOW_MIN}
                    max={SEND_WINDOW_MAX}
                    value={windowEnd}
                    onChange={(event) => setWindowEnd(event.target.value)}
                  />
                </div>
              </div>
              <div className="flex flex-wrap gap-1.5" role="group" aria-label="Dias de envio">
                {WEEKDAYS.map((day) => {
                  const on = weekdays.includes(day.iso);
                  return (
                    <button
                      key={day.iso}
                      type="button"
                      aria-pressed={on}
                      onClick={() =>
                        setWeekdays(
                          on
                            ? weekdays.filter((value) => value !== day.iso)
                            : [...weekdays, day.iso].sort(),
                        )
                      }
                      className={cn(
                        "min-w-[3rem] rounded-full border px-3 py-1.5 text-sm",
                        on
                          ? "border-primary bg-primary text-primary-foreground"
                          : "border-border/60",
                      )}
                    >
                      {day.short}
                    </button>
                  );
                })}
              </div>
              {!validWindow(windowStart, windowEnd) ? (
                <p className="text-xs text-destructive">
                  O envio vai das 8h às 20h, e o fim precisa ser depois do início.
                </p>
              ) : null}
            </fieldset>

            <fieldset className="space-y-2">
              <legend className="text-sm font-medium">Quando começar</legend>
              <div className="grid grid-cols-2 gap-2">
                {(["now", "scheduled"] as const).map((mode) => (
                  <button
                    key={mode}
                    type="button"
                    aria-pressed={startMode === mode}
                    onClick={() => setStartMode(mode)}
                    className={cn(
                      "rounded-2xl border p-3 text-sm font-medium",
                      startMode === mode ? "border-primary bg-primary/5" : "border-border/60",
                    )}
                  >
                    {mode === "now" ? "Assim que eu iniciar" : "Agendar"}
                  </button>
                ))}
              </div>
              {startMode === "scheduled" ? (
                <div className="grid grid-cols-2 gap-3">
                  <Input
                    type="date"
                    aria-label="Dia de início"
                    value={startDate}
                    min={todayInSaoPaulo()}
                    onChange={(event) => setStartDate(event.target.value)}
                  />
                  <Input
                    type="time"
                    aria-label="Hora de início"
                    value={startTime}
                    onChange={(event) => setStartTime(event.target.value)}
                  />
                </div>
              ) : null}
            </fieldset>

            <p className="rounded-2xl bg-muted/50 p-3 text-sm" data-testid="sending-estimate">
              {perDay > 0 ? (
                <>
                  Cerca de <strong>{formatCount(perDay)}</strong> mensagens por dia de envio
                  {days !== null && audienceCount > 0 ? (
                    <>
                      {" "}
                      · {formatCount(audienceCount)} contatos em {days} dia{days > 1 ? "s" : ""}
                    </>
                  ) : null}
                  .
                </>
              ) : (
                "Sem número conectado agora: a campanha só começa quando houver um."
              )}
            </p>
          </div>
        ) : null}

        {current.key === "review" && draft && fromBase && meiResult ? (
          <div className="rounded-2xl bg-muted/50 p-3 text-sm" data-testid="audience-base-summary">
            <p>
              <strong>{formatCount(meiResult.inserted)}</strong> contatos da Base de Leads já
              entraram na campanha.
            </p>
            {describeExclusions(meiResult.excluded).length > 0 ? (
              <p className="text-muted-foreground">
                Ficaram de fora: {describeExclusions(meiResult.excluded).join(", ")}.
              </p>
            ) : null}
            {meiResult.inserted < meiQuantity ? (
              <p className="text-muted-foreground">
                Entraram menos que o pedido: o público escolhido acabou ou ainda há contatos a
                buscar. Volte e peça de novo para trazer mais.
              </p>
            ) : null}
          </div>
        ) : null}

        {current.key === "review" && draft ? (
          <CampaignLaunchReview
            campaignId={draft.id}
            campaignName={name.trim()}
            scheduled={startMode === "scheduled"}
            onLaunched={() => onFinished(draft.id)}
          />
        ) : null}
      </GlassCard>

      {/* Na rolagem normal: no celular a barra fixa do menu ficaria por cima de uma barra fixa aqui. */}
      <div>
        <div className="mx-auto flex max-w-3xl gap-2">
          <Button
            variant="outline"
            className="flex-1 sm:flex-none"
            onClick={() => (step === 0 ? onClose() : setStep(step - 1))}
            disabled={busy}
          >
            <ArrowLeft className="mr-2 h-4 w-4" aria-hidden />
            {step === 0 ? "Cancelar" : "Voltar"}
          </Button>
          {current.key === "review" ? (
            <Button variant="ghost" className="flex-1 sm:ml-auto sm:flex-none" onClick={onClose}>
              Deixar como rascunho
            </Button>
          ) : (
            <Button
              className="flex-1 sm:ml-auto sm:flex-none"
              onClick={() => void goNext()}
              disabled={!stepValid[step] || busy}
            >
              {busy ? busyLabel : step === 3 ? "Revisar" : "Continuar"}
              <ArrowRight className="ml-2 h-4 w-4" aria-hidden />
            </Button>
          )}
        </div>
      </div>
    </div>
  );
}

/** A abertura como vai chegar (spintax, empresa e "responda SAIR" já completados) e o tamanho dela. */
function OpeningPreview({
  message,
  agentName,
  companyName,
}: {
  message: string;
  agentName?: string | null;
  companyName?: string | null;
}) {
  const preview = openingPreview(message, { agentName, companyName });
  const tooLong = preview.issues.includes("too_long");
  return (
    <div className="space-y-1.5">
      <WhatsAppBubble text={preview.text} />
      <p className={cn("text-xs", tooLong ? "text-destructive" : "text-muted-foreground")}>
        {preview.length}/{OPENING_MAX_CHARS} caracteres.{" "}
        {tooLong
          ? "Encurte: a primeira mensagem precisa ser curta."
          : "Já inclui quem está falando e o aviso para responder SAIR."}{" "}
        {preview.variants > 1
          ? `Esta versão gera ${preview.variants} variações.`
          : "Dica: escreva {oi|olá} para variar o texto de cada envio."}
      </p>
    </div>
  );
}
