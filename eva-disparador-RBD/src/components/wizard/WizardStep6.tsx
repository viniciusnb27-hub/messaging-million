import { useRef, useCallback, useEffect, useMemo, useState } from "react";
import { useAgentStore } from "@/stores/agentStore";
import { Card, CardContent } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import { Checkbox } from "@/components/ui/checkbox";
import { Switch } from "@/components/ui/switch";
import {
  Accordion,
  AccordionContent,
  AccordionItem,
  AccordionTrigger,
} from "@/components/ui/accordion";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Separator } from "@/components/ui/separator";
import {
  Sparkles,
  Zap,
  DollarSign,
  Smile,
  CheckCircle2,
  AlertCircle,
  Settings,
  Wand2,
  Plug,
  Send,
  Users,
  Cpu,
} from "lucide-react";
import { compileAgentPrompt } from "@/lib/compilePrompt";
import { supabase } from "@/integrations/supabase/client";
import { toast } from "sonner";

type CrmPipeline = { id: string; name: string };
type CrmStage = { id: string; pipeline_id: string; name: string; position: number };

const formatPhone = (digits: string) => {
  if (digits.length <= 2) return digits;
  if (digits.length <= 4) return `${digits.slice(0, 2)} ${digits.slice(2)}`;
  if (digits.length <= 9) return `${digits.slice(0, 2)} ${digits.slice(2, 4)} ${digits.slice(4)}`;
  return `${digits.slice(0, 2)} ${digits.slice(2, 4)} ${digits.slice(4, 9)}-${digits.slice(9)}`;
};

// Dono (10/11/2026): na EVA o único modelo dos agentes é o GPT-6 Luna.
const llmOptions = [
  {
    provider: "openai" as const,
    model: "gpt-6-luna",
    name: "GPT-6 Luna",
    desc: "Modelo único dos agentes da EVA",
    speed: "⚡⚡⚡",
    quality: "⭐⭐⭐⭐",
    cost: "$",
  },
];

const standardVars = [
  { label: "👤 Nome", value: "{{nome_contato}}" },
  { label: "📱 Telefone", value: "{{telefone}}" },
  { label: "📅 Data", value: "{{data}}" },
  { label: "🤖 Agente", value: "{{agente}}" },
  { label: "📋 Todas P&R", value: "{{perguntas_respostas}}" },
  { label: "📄 Resumo da conversa", value: "{{resumo_conversa}}" },
];

const emojiList = [
  "👋",
  "😊",
  "✅",
  "📋",
  "👤",
  "📱",
  "📅",
  "🎯",
  "💰",
  "🔥",
  "⭐",
  "📝",
  "📞",
  "💼",
  "🏢",
  "❤️",
  "👍",
  "🙏",
  "🚀",
  "💡",
  "✨",
  "🏆",
  "💪",
  "🤝",
  "📊",
  "🔑",
  "💳",
  "🛒",
  "📦",
  "🎉",
];

export function WizardStep6() {
  const { wizardData, updateWizardData } = useAgentStore();
  const needsApiKey =
    wizardData.llm_provider === "openai" || wizardData.llm_provider === "deepseek";
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const [emojiOpen, setEmojiOpen] = useState(false);

  const [pipelines, setPipelines] = useState<CrmPipeline[]>([]);
  const [stages, setStages] = useState<CrmStage[]>([]);

  useEffect(() => {
    Promise.all([
      supabase.from("pipelines").select("id, name").is("archived_at", null).order("position"),
      supabase.from("pipeline_stages").select("id, pipeline_id, name, position").order("position"),
    ]).then(([pipelineResult, stageResult]) => {
      setPipelines((pipelineResult.data as CrmPipeline[]) || []);
      setStages((stageResult.data as CrmStage[]) || []);
    });
  }, []);

  const pipelineStages = useMemo(
    () => stages.filter((stage) => stage.pipeline_id === wizardData.crm_pipeline_id),
    [stages, wizardData.crm_pipeline_id],
  );

  const handleGeneratePrompt = () => {
    const generated = compileAgentPrompt(wizardData as any);
    updateWizardData({ custom_prompt: generated });
  };

  const insertAtCursor = useCallback(
    (text: string) => {
      const el = textareaRef.current;
      if (!el) {
        updateWizardData({
          transfer_summary_template: wizardData.transfer_summary_template + text,
        });
        return;
      }
      const start = el.selectionStart ?? wizardData.transfer_summary_template.length;
      const end = el.selectionEnd ?? start;
      const before = wizardData.transfer_summary_template.slice(0, start);
      const after = wizardData.transfer_summary_template.slice(end);
      const newVal = before + text + after;
      updateWizardData({ transfer_summary_template: newVal });
      requestAnimationFrame(() => {
        el.focus();
        const pos = start + text.length;
        el.setSelectionRange(pos, pos);
      });
    },
    [wizardData.transfer_summary_template, updateWizardData],
  );

  const questions = wizardData.qualification_questions || [];

  // Build preview
  let preview = wizardData.transfer_summary_template
    .replace(/\{\{nome_contato\}\}/g, "João Silva")
    .replace(/\{\{telefone\}\}/g, "+5511999999999")
    .replace(/\{\{data\}\}/g, new Date().toLocaleDateString("pt-BR"))
    .replace(/\{\{agente\}\}/g, wizardData.agent_persona_name || "Meu Agente");

  // Replace individual question vars
  questions.forEach((q: any, i: number) => {
    const num = i + 1;
    preview = preview
      .replace(new RegExp(`\\{\\{pergunta_${num}\\}\\}`, "g"), q.question || `Pergunta ${num}`)
      .replace(new RegExp(`\\{\\{resposta_${num}\\}\\}`, "g"), `Resposta do lead ${num}`);
  });

  // Replace bulk
  const bulkExample =
    questions.length > 0
      ? questions
          .map((q: any, i: number) => `*${i + 1}. ${q.question}*\n→ Resposta do lead`)
          .join("\n")
      : "1. Orçamento: R$5.000\n2. Prazo: 30 dias";
  preview = preview.replace(/\{\{perguntas_respostas\}\}/g, bulkExample);
  preview = preview.replace(
    /\{\{resumo_conversa\}\}/g,
    "Lead demonstrou interesse no plano premium, mencionou orçamento de R$5.000 e prazo de 30 dias. Próximo passo: agendar reunião de fechamento.",
  );

  return (
    <Accordion type="multiple" defaultValue={["transfer"]} className="space-y-3">
      {/* Transfer */}
      <AccordionItem value="transfer" className="border rounded-lg px-4">
        <AccordionTrigger className="hover:no-underline">
          <span className="flex items-center gap-2 text-base font-semibold">
            <Send className="h-4 w-4" />
            Transferência
          </span>
        </AccordionTrigger>
        <AccordionContent className="pt-2">
          <div className="space-y-4">
            <div className="grid grid-cols-2 gap-4">
              <div className="space-y-2">
                <Label className="text-xs">Número WhatsApp de destino</Label>
                <Input
                  value={formatPhone(wizardData.transfer_number.replace(/\D/g, ""))}
                  onChange={(e) => {
                    const raw = e.target.value.replace(/\D/g, "").slice(0, 13);
                    updateWizardData({ transfer_number: raw });
                  }}
                  placeholder="55 11 99999-9999"
                />
                {(() => {
                  const digits = wizardData.transfer_number.replace(/\D/g, "");
                  if (digits.length === 0) return null;
                  if (digits.length >= 12 && digits.length <= 13) {
                    return (
                      <p className="text-xs text-green-500 flex items-center gap-1">
                        <CheckCircle2 className="h-3 w-3" /> Formato válido
                      </p>
                    );
                  }
                  return (
                    <p className="text-xs text-destructive flex items-center gap-1">
                      <AlertCircle className="h-3 w-3" /> Número incompleto — use: 55 + DDD + número
                    </p>
                  );
                })()}
              </div>
              <div className="space-y-2">
                <Label className="text-xs">Gatilho de transferência</Label>
                <Select
                  value={wizardData.transfer_trigger}
                  onValueChange={(v) => updateWizardData({ transfer_trigger: v })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="after_all_questions">Após todas as perguntas</SelectItem>
                    <SelectItem value="after_specific">Após pergunta específica</SelectItem>
                    <SelectItem value="on_pause">Quando o agente for pausado</SelectItem>
                  </SelectContent>
                </Select>
              </div>
            </div>

            <div className="space-y-4 rounded-lg border p-4">
              <div className="flex items-center justify-between gap-4">
                <div>
                  <Label
                    htmlFor="crm-transfer"
                    className="text-sm font-medium flex items-center gap-2"
                  >
                    <Users className="h-3.5 w-3.5" />
                    Adicionar ao CRM ao transferir
                  </Label>
                  <p className="text-xs text-muted-foreground">
                    Cria um lead vinculado a esta conversa sem alterar o envio do resumo.
                  </p>
                </div>
                <Switch
                  id="crm-transfer"
                  checked={wizardData.crm_enabled}
                  onCheckedChange={(checked) => updateWizardData({ crm_enabled: checked })}
                />
              </div>

              {wizardData.crm_enabled && (
                <div className="grid grid-cols-1 gap-4 md:grid-cols-3">
                  <div className="space-y-2">
                    <Label className="text-xs">Pipeline</Label>
                    <Select
                      value={wizardData.crm_pipeline_id}
                      onValueChange={(value) =>
                        updateWizardData({ crm_pipeline_id: value, crm_default_stage_id: "" })
                      }
                    >
                      <SelectTrigger>
                        <SelectValue placeholder="Selecione o pipeline" />
                      </SelectTrigger>
                      <SelectContent>
                        {pipelines.map((pipeline) => (
                          <SelectItem key={pipeline.id} value={pipeline.id}>
                            {pipeline.name}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                  </div>
                  <div className="space-y-2">
                    <Label className="text-xs">Stage inicial</Label>
                    <Select
                      value={wizardData.crm_default_stage_id || "first"}
                      disabled={!wizardData.crm_pipeline_id}
                      onValueChange={(value) =>
                        updateWizardData({ crm_default_stage_id: value === "first" ? "" : value })
                      }
                    >
                      <SelectTrigger>
                        <SelectValue placeholder="Primeira etapa" />
                      </SelectTrigger>
                      <SelectContent>
                        <SelectItem value="first">Primeira etapa do pipeline</SelectItem>
                        {pipelineStages.map((stage) => (
                          <SelectItem key={stage.id} value={stage.id}>
                            {stage.name}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                  </div>
                  <div className="space-y-2">
                    <Label className="text-xs">Atribuição</Label>
                    <Select
                      value={wizardData.crm_assignment}
                      onValueChange={(value: "round_robin" | "unassigned") =>
                        updateWizardData({ crm_assignment: value })
                      }
                    >
                      <SelectTrigger>
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        <SelectItem value="round_robin">Round-robin entre vendedores</SelectItem>
                        <SelectItem value="unassigned">Deixar sem responsável</SelectItem>
                      </SelectContent>
                    </Select>
                  </div>
                </div>
              )}
            </div>

            {/* Rich template editor */}
            <div className="space-y-2">
              <Label className="text-xs">Template do resumo</Label>

              {/* Variable chips */}
              <div className="flex flex-wrap gap-1.5 items-center">
                {standardVars.map((v) => (
                  <Badge
                    key={v.value}
                    variant="outline"
                    className="cursor-pointer hover:bg-primary/10 transition-colors text-xs"
                    onClick={() => insertAtCursor(v.value)}
                  >
                    {v.label}
                  </Badge>
                ))}

                {/* Emoji picker */}
                <Popover open={emojiOpen} onOpenChange={setEmojiOpen}>
                  <PopoverTrigger asChild>
                    <Button variant="outline" size="sm" className="h-6 w-6 p-0">
                      <Smile className="h-3.5 w-3.5" />
                    </Button>
                  </PopoverTrigger>
                  <PopoverContent className="w-64 p-2" align="start">
                    <div className="grid grid-cols-10 gap-1">
                      {emojiList.map((emoji) => (
                        <button
                          key={emoji}
                          className="text-lg hover:bg-muted rounded p-0.5 transition-colors"
                          onClick={() => {
                            insertAtCursor(emoji);
                            setEmojiOpen(false);
                          }}
                        >
                          {emoji}
                        </button>
                      ))}
                    </div>
                  </PopoverContent>
                </Popover>
              </div>

              {/* Question-specific variables */}
              {questions.length > 0 && (
                <div className="space-y-1">
                  <p className="text-xs text-muted-foreground font-medium">
                    Perguntas cadastradas:
                  </p>
                  <div className="flex flex-wrap gap-1.5">
                    {questions.map((q: any, i: number) => {
                      const num = i + 1;
                      const truncated =
                        (q.question || "").length > 20
                          ? (q.question || "").slice(0, 20) + "…"
                          : q.question || `Pergunta ${num}`;
                      return (
                        <div key={q.id} className="flex gap-1">
                          <Badge
                            variant="outline"
                            className="cursor-pointer hover:bg-primary/10 transition-colors text-xs"
                            onClick={() => insertAtCursor(`{{pergunta_${num}}}`)}
                          >
                            📝{q.media?.file_url ? "📎" : ""} P{num}: {truncated}
                          </Badge>
                          <Badge
                            variant="outline"
                            className="cursor-pointer hover:bg-primary/10 transition-colors text-xs"
                            onClick={() => insertAtCursor(`{{resposta_${num}}}`)}
                          >
                            💬 R{num}
                          </Badge>
                        </div>
                      );
                    })}
                  </div>
                </div>
              )}
              {questions.length === 0 && (
                <p className="text-xs text-muted-foreground italic">
                  Cadastre perguntas no Step 4 para usar variáveis individuais
                </p>
              )}

              <Textarea
                ref={textareaRef}
                value={wizardData.transfer_summary_template}
                onChange={(e) => updateWizardData({ transfer_summary_template: e.target.value })}
                rows={6}
              />
            </div>

            <div className="rounded-lg bg-muted/50 p-4">
              <p className="text-xs font-medium text-muted-foreground mb-2">Preview do resumo:</p>
              <pre className="text-sm whitespace-pre-wrap">{preview}</pre>
            </div>
          </div>
        </AccordionContent>
      </AccordionItem>

      {/* Integrations */}
      <AccordionItem value="integrations" className="border rounded-lg px-4">
        <AccordionTrigger className="hover:no-underline">
          <span className="flex items-center gap-2 text-base font-semibold">
            <Plug className="h-4 w-4" />
            Integrações
          </span>
        </AccordionTrigger>
        <AccordionContent className="pt-2">
          <ClinicConfigCard />
        </AccordionContent>
      </AccordionItem>

      {/* LLM */}
      <AccordionItem value="model" className="border rounded-lg px-4">
        <AccordionTrigger className="hover:no-underline">
          <span className="flex items-center gap-2 text-base font-semibold">
            <Cpu className="h-4 w-4" />
            Modelo de IA
          </span>
        </AccordionTrigger>
        <AccordionContent className="pt-2">
          <div className="space-y-4">
            <div className="grid grid-cols-1 gap-3">
              {llmOptions.map((opt) => (
                <Card
                  key={opt.model}
                  className={`cursor-pointer transition-all ${wizardData.llm_model === opt.model ? "border-primary ring-2 ring-primary/20" : "hover:border-primary/30"}`}
                  onClick={() =>
                    updateWizardData({ llm_provider: opt.provider, llm_model: opt.model })
                  }
                >
                  <CardContent className="flex items-center justify-between p-4">
                    <div>
                      <p className="font-medium text-sm">{opt.name}</p>
                      <p className="text-xs text-muted-foreground">{opt.desc}</p>
                    </div>
                    <div className="flex items-center gap-4 text-xs text-muted-foreground">
                      <span className="flex items-center gap-1">
                        <Zap className="h-3 w-3" />
                        {opt.speed}
                      </span>
                      <span className="flex items-center gap-1">
                        <Sparkles className="h-3 w-3" />
                        {opt.quality}
                      </span>
                      <span className="flex items-center gap-1">
                        <DollarSign className="h-3 w-3" />
                        {opt.cost}
                      </span>
                    </div>
                  </CardContent>
                </Card>
              ))}
            </div>

            {needsApiKey && (
              <div className="space-y-2">
                <Label>
                  API Key ({wizardData.llm_provider === "openai" ? "OpenAI" : "DeepSeek"})
                </Label>
                <Input
                  type="password"
                  value={wizardData.llm_api_key}
                  onChange={(e) => updateWizardData({ llm_api_key: e.target.value })}
                  placeholder="sk-..."
                />
              </div>
            )}
          </div>
        </AccordionContent>
      </AccordionItem>

      {/* Advanced: custom prompt editor */}
      <AccordionItem value="advanced" className="border rounded-lg px-4">
        <AccordionTrigger className="hover:no-underline">
          <span className="flex items-center gap-2 text-base font-semibold">
            <Settings className="h-4 w-4" />
            Avançado — Prompt manual
          </span>
        </AccordionTrigger>
        <AccordionContent className="pt-2">
          <div className="space-y-3">
            <div className="rounded-lg border border-destructive/40 bg-destructive/10 p-3 flex gap-2">
              <AlertCircle className="h-4 w-4 text-destructive shrink-0 mt-0.5" />
              <p className="text-xs text-foreground">
                <strong>Recurso avançado.</strong> Editar manualmente desativa a geração automática
                a partir dos campos do wizard. O texto abaixo será enviado direto para a IA.
              </p>
            </div>

            <div className="flex items-center gap-2">
              <Checkbox
                id="custom-prompt-enabled"
                checked={wizardData.custom_prompt_enabled}
                onCheckedChange={(c) => updateWizardData({ custom_prompt_enabled: !!c })}
              />
              <Label htmlFor="custom-prompt-enabled" className="cursor-pointer text-sm">
                Usar prompt customizado ao salvar
              </Label>
            </div>

            <Button variant="outline" size="sm" onClick={handleGeneratePrompt}>
              <Wand2 className="h-4 w-4 mr-1" />
              Gerar prompt a partir dos campos
            </Button>

            <Textarea
              value={wizardData.custom_prompt}
              onChange={(e) => updateWizardData({ custom_prompt: e.target.value })}
              rows={20}
              placeholder='Clique em "Gerar prompt a partir dos campos" para popular este editor, ou escreva seu prompt do zero...'
              className="font-mono text-xs"
            />
            <p className="text-xs text-muted-foreground">
              {wizardData.custom_prompt.length} caracteres
            </p>
          </div>
        </AccordionContent>
      </AccordionItem>
    </Accordion>
  );
}

const CLINIC_OPTIONAL_FIELDS = [
  { key: "email", label: "E-mail" },
  { key: "birth_date", label: "Data de nascimento" },
] as const;

function MobiMedicalLogo({ size = 40 }: { size?: number }) {
  return (
    <div
      className="flex items-center justify-center rounded-xl shrink-0"
      style={{ width: size, height: size, background: "linear-gradient(135deg, #17b3c4, #0d8ea0)" }}
      aria-label="MobiMedical"
    >
      <span className="font-bold text-white" style={{ fontSize: size * 0.42, lineHeight: 1 }}>
        M+
      </span>
    </div>
  );
}

function ClinicConfigCard() {
  const { wizardData, updateWizardData } = useAgentStore();
  const [cfgOpen, setCfgOpen] = useState(false);

  const required = wizardData.clinic_required_fields || ["name", "cpf"];

  const toggleOptional = (key: string, checked: boolean) => {
    const base = new Set(required);
    base.add("name");
    base.add("cpf");
    if (checked) base.add(key);
    else base.delete(key);
    updateWizardData({ clinic_required_fields: Array.from(base) });
  };

  const enabled = wizardData.clinic_enabled;

  return (
    <div className="space-y-3">
      <div
        className={`flex items-center justify-between gap-4 rounded-md border p-3 transition-opacity ${
          enabled ? "" : "opacity-70"
        }`}
      >
        <div className="flex items-center gap-3 min-w-0">
          <MobiMedicalLogo />
          <div className="min-w-0">
            <div className="flex items-center gap-2">
              <p className="font-medium text-sm truncate">MobiMedical</p>
              {enabled && (
                <Badge
                  variant="outline"
                  className="border-green-500/40 bg-green-500/10 text-green-600 text-[10px] px-1.5 py-0"
                >
                  Ativo
                </Badge>
              )}
            </div>
            <p className="text-xs text-muted-foreground truncate">
              Cadastro, agendamento e pronto atendimento na clínica.
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2 shrink-0">
          {enabled && (
            <Button
              variant="outline"
              size="sm"
              onClick={() => setCfgOpen(true)}
              className="gap-1.5"
            >
              <Settings className="h-3.5 w-3.5" />
              Configurar
            </Button>
          )}
          <Switch
            id="clinic-enabled"
            checked={enabled}
            onCheckedChange={(checked) => updateWizardData({ clinic_enabled: checked })}
          />
        </div>
      </div>

      <Dialog open={cfgOpen} onOpenChange={setCfgOpen}>
        <DialogContent className="max-w-2xl max-h-[85vh] overflow-y-auto">
          <DialogHeader>
            <div className="flex items-center gap-3">
              <MobiMedicalLogo size={36} />
              <div>
                <DialogTitle>Configurar MobiMedical</DialogTitle>
                <DialogDescription>
                  Defina a oferta, os dados coletados e os fluxos de atendimento da clínica.
                </DialogDescription>
              </div>
            </div>
          </DialogHeader>

          <div className="space-y-6 pt-2">
            <div className="rounded-md border border-primary/30 bg-primary/5 p-3 text-xs text-muted-foreground">
              <span className="font-medium text-foreground">
                ✨ Integração gerenciada pela plataforma.
              </span>{" "}
              Credenciais e endpoint da API Medical já estão configurados globalmente — você só
              define a oferta e os dados a coletar.
            </div>

            {/* Seção: Oferta e cadastro */}
            <div className="space-y-4">
              <Label className="text-sm font-semibold">Oferta e cadastro</Label>
              <Separator />

              <div className="space-y-2">
                <Label className="text-xs">Descrição da oferta (rótulo mostrado pela IA)</Label>
                <Input
                  value={wizardData.clinic_free_consult_label}
                  onChange={(e) => updateWizardData({ clinic_free_consult_label: e.target.value })}
                  placeholder="consulta grátis com clínico geral"
                />
                <p className="text-[11px] text-muted-foreground">
                  Ex.: "consulta grátis", "avaliação sem custo", "primeira consulta cortesia".
                  Aparece na pergunta de qualificação injetada automaticamente no Step 4.
                </p>
              </div>

              <div className="space-y-2">
                <Label className="text-xs">
                  Link de cadastro (fallback — caso o lead prefira se cadastrar sozinho)
                </Label>
                <Input
                  value={wizardData.clinic_registration_link}
                  onChange={(e) => updateWizardData({ clinic_registration_link: e.target.value })}
                  placeholder="https://clinica.exemplo.com/cadastro"
                />
              </div>

              <div className="space-y-2">
                <Label className="text-xs">URL do portal (login do paciente)</Label>
                <Input
                  value={wizardData.clinic_portal_url}
                  onChange={(e) => updateWizardData({ clinic_portal_url: e.target.value })}
                  placeholder="https://portal.mobimedical.com.br/"
                />
                <p className="text-[11px] text-muted-foreground">
                  Link de acesso ao portal. A ativação deve usar senha temporária aleatória ou link
                  expirável; CPF nunca pode ser usado como senha nem enviado como credencial.
                </p>
              </div>

              <div className="space-y-2">
                <Label className="text-xs">Campos a coletar no WhatsApp</Label>
                <div className="flex flex-wrap gap-4">
                  <div className="flex items-center gap-2 opacity-70">
                    <Checkbox checked disabled id="clinic-f-name" />
                    <Label htmlFor="clinic-f-name" className="text-sm">
                      Nome (obrigatório)
                    </Label>
                  </div>
                  <div className="flex items-center gap-2 opacity-70">
                    <Checkbox checked disabled id="clinic-f-cpf" />
                    <Label htmlFor="clinic-f-cpf" className="text-sm">
                      CPF (obrigatório)
                    </Label>
                  </div>
                  {CLINIC_OPTIONAL_FIELDS.map((f) => (
                    <div key={f.key} className="flex items-center gap-2">
                      <Checkbox
                        id={`clinic-f-${f.key}`}
                        checked={required.includes(f.key)}
                        onCheckedChange={(c) => toggleOptional(f.key, !!c)}
                      />
                      <Label htmlFor={`clinic-f-${f.key}`} className="text-sm cursor-pointer">
                        {f.label}
                      </Label>
                    </div>
                  ))}
                </div>
                <div className="mt-2 rounded-md bg-muted/50 p-2 text-[11px] font-mono text-muted-foreground space-y-0.5">
                  <p className="font-sans font-medium text-foreground">
                    Marcadores que a IA emitirá:
                  </p>
                  {required.map((f) => (
                    <div key={f}>SET_LEAD_FIELD:{f}=&lt;valor&gt;</div>
                  ))}
                  <div className="pt-1">CREATE_CLINIC_ACCOUNT (só após confirmação do lead)</div>
                </div>
                <p className="text-xs text-muted-foreground">
                  A IA pedirá esses dados um por vez. Após o lead confirmar, o backend cria a conta
                  usando os dados capturados na API Medical.
                </p>
              </div>

              <div className="flex items-center justify-between gap-4 rounded-md border p-3">
                <div>
                  <Label htmlFor="clinic-keep-open" className="text-xs">
                    Continuar disponível após criar a conta
                  </Label>
                  <p className="text-[11px] text-muted-foreground">
                    Em vez de encerrar, o agente assume um tom receptivo e continua respondendo
                    dúvidas (acesso, portal, clínica) após criar a conta. Ideal para prospecção que
                    vira atendimento.
                  </p>
                </div>
                <Switch
                  id="clinic-keep-open"
                  checked={wizardData.clinic_keep_open_after_account}
                  onCheckedChange={(checked) =>
                    updateWizardData({ clinic_keep_open_after_account: checked })
                  }
                />
              </div>
            </div>

            {/* Seção: Fluxos de atendimento */}
            <div className="space-y-4">
              <Label className="text-sm font-semibold">Fluxos de atendimento</Label>
              <Separator />

              <div className="flex items-center justify-between gap-4">
                <div>
                  <Label htmlFor="clinic-scheduling-enabled" className="text-xs">
                    Caminho 1 — Agendar com especialista (venda)
                  </Label>
                  <p className="text-[11px] text-muted-foreground">
                    O agente conduz o agendamento no chat (especialidade → dia → horário), cria a
                    consulta e envia o link de pagamento.
                  </p>
                </div>
                <Switch
                  id="clinic-scheduling-enabled"
                  checked={wizardData.clinic_scheduling_enabled}
                  onCheckedChange={(checked) =>
                    updateWizardData({ clinic_scheduling_enabled: checked })
                  }
                />
              </div>

              <div className="flex items-center justify-between gap-4">
                <div>
                  <Label htmlFor="clinic-pronto-atendimento-enabled" className="text-xs">
                    Caminho 2 — Pronto Atendimento (link de acesso)
                  </Label>
                  <p className="text-[11px] text-muted-foreground">
                    O agente cria/identifica o paciente e envia um link de acesso imediato. Enfatiza
                    atendimento rápido.
                  </p>
                </div>
                <Switch
                  id="clinic-pronto-atendimento-enabled"
                  checked={wizardData.clinic_pronto_atendimento_enabled}
                  onCheckedChange={(checked) =>
                    updateWizardData({ clinic_pronto_atendimento_enabled: checked })
                  }
                />
              </div>

              {wizardData.clinic_pronto_atendimento_enabled && (
                <div className="flex items-center justify-between gap-4 pl-4 border-l-2 border-muted">
                  <div>
                    <Label htmlFor="clinic-magic-link-enabled" className="text-xs">
                      Permitir gerar link de acesso (login-patient)
                    </Label>
                    <p className="text-[11px] text-muted-foreground">
                      Necessário para o Caminho 2 enviar o link de acesso.
                    </p>
                  </div>
                  <Switch
                    id="clinic-magic-link-enabled"
                    checked={wizardData.clinic_magic_link_enabled}
                    onCheckedChange={(checked) =>
                      updateWizardData({ clinic_magic_link_enabled: checked })
                    }
                  />
                </div>
              )}

              <div className="space-y-2">
                <Label htmlFor="clinic-sla-minutes" className="text-xs">
                  SLA de atendimento (minutos)
                </Label>
                <Input
                  id="clinic-sla-minutes"
                  type="number"
                  value={wizardData.clinic_sla_minutes}
                  onChange={(e) =>
                    updateWizardData({ clinic_sla_minutes: Number(e.target.value) || 0 })
                  }
                />
                <p className="text-[11px] text-muted-foreground">
                  Usado nas mensagens como "em até X minutos".
                </p>
              </div>
            </div>

            {/* Seção: Preços das consultas */}
            {wizardData.clinic_scheduling_enabled && (
              <div className="space-y-4">
                <Label className="text-sm font-semibold">Preços das consultas</Label>
                <Separator />
                <div className="space-y-3">
                  {wizardData.clinic_pricing_rules.map((rule, i) => (
                    <div key={i} className="grid grid-cols-[2fr_1fr_1fr] gap-2 items-end">
                      <div className="space-y-1">
                        <Label className="text-[11px] text-muted-foreground">Label</Label>
                        <Input
                          value={rule.label}
                          onChange={(e) => {
                            const next = wizardData.clinic_pricing_rules.map((r, idx) =>
                              idx === i ? { ...r, label: e.target.value } : r,
                            );
                            updateWizardData({ clinic_pricing_rules: next });
                          }}
                        />
                      </div>
                      <div className="space-y-1">
                        <Label className="text-[11px] text-muted-foreground">
                          Não assinante R$
                        </Label>
                        <Input
                          type="number"
                          value={rule.original_price}
                          onChange={(e) => {
                            const next = wizardData.clinic_pricing_rules.map((r, idx) =>
                              idx === i ? { ...r, original_price: Number(e.target.value) || 0 } : r,
                            );
                            updateWizardData({ clinic_pricing_rules: next });
                          }}
                        />
                      </div>
                      <div className="space-y-1">
                        <Label className="text-[11px] text-muted-foreground">Assinante R$</Label>
                        <Input
                          type="number"
                          value={rule.promo_price}
                          onChange={(e) => {
                            const next = wizardData.clinic_pricing_rules.map((r, idx) =>
                              idx === i ? { ...r, promo_price: Number(e.target.value) || 0 } : r,
                            );
                            updateWizardData({ clinic_pricing_rules: next });
                          }}
                        />
                      </div>
                    </div>
                  ))}
                  <p className="text-[11px] text-muted-foreground">
                    Campos de referência. O agente, o portal e o simulador usam a tabela única de
                    preço aprovada (especialista; psicologia e nutrição, detectados pelo nome). A
                    lista de especialidades vem ao vivo da clínica.
                  </p>
                </div>
              </div>
            )}

            {/* Seção: Teste grátis */}
            <div className="space-y-4">
              <Label className="text-sm font-semibold">Teste grátis</Label>
              <Separator />

              <div className="flex items-center justify-between gap-4">
                <div>
                  <Label htmlFor="clinic-free-trial-enabled" className="text-xs">
                    Oferecer teste grátis quando houver muita objeção
                  </Label>
                  <p className="text-[11px] text-muted-foreground">
                    Se o lead resistir à compra, o agente oferece um período de teste. Ao aceitar,
                    cria o cadastro, aplica uma tag e entrega as credenciais.
                  </p>
                </div>
                <Switch
                  id="clinic-free-trial-enabled"
                  checked={wizardData.clinic_free_trial_enabled}
                  onCheckedChange={(checked) =>
                    updateWizardData({ clinic_free_trial_enabled: checked })
                  }
                />
              </div>

              {wizardData.clinic_free_trial_enabled && (
                <div className="space-y-4">
                  <div className="space-y-2">
                    <Label htmlFor="clinic-free-trial-days" className="text-xs">
                      Duração do teste (dias)
                    </Label>
                    <Input
                      id="clinic-free-trial-days"
                      type="number"
                      value={wizardData.clinic_free_trial_days}
                      onChange={(e) =>
                        updateWizardData({ clinic_free_trial_days: Number(e.target.value) || 0 })
                      }
                    />
                  </div>

                  <div className="space-y-2">
                    <Label htmlFor="clinic-free-trial-tag-name" className="text-xs">
                      Tag aplicada ao lead de teste
                    </Label>
                    <Input
                      id="clinic-free-trial-tag-name"
                      value={wizardData.clinic_free_trial_tag_name}
                      onChange={(e) =>
                        updateWizardData({ clinic_free_trial_tag_name: e.target.value })
                      }
                    />
                    <p className="text-[11px] text-muted-foreground">
                      A tag é criada na clínica (se não existir) e associada ao paciente.
                    </p>
                  </div>

                  <div className="flex items-center justify-between gap-4">
                    <div>
                      <Label htmlFor="clinic-free-trial-set-expiry" className="text-xs">
                        Expirar acesso automaticamente ao fim do teste
                      </Label>
                      <p className="text-[11px] text-muted-foreground">
                        Define a data de expiração do plano (hoje + dias) no cadastro, para a
                        clínica cortar o acesso ao fim do período.
                      </p>
                    </div>
                    <Switch
                      id="clinic-free-trial-set-expiry"
                      checked={wizardData.clinic_free_trial_set_expiry}
                      onCheckedChange={(checked) =>
                        updateWizardData({ clinic_free_trial_set_expiry: checked })
                      }
                    />
                  </div>
                </div>
              )}
            </div>
          </div>
        </DialogContent>
      </Dialog>
    </div>
  );
}
