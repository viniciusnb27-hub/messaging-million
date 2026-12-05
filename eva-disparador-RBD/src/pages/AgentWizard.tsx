import { useNavigate, useParams } from "react-router-dom";
import { Check } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useAgentStore } from "@/stores/agentStore";
import { useAuthStore } from "@/stores/authStore";
import { supabase } from "@/integrations/supabase/client";
import { compileAgentPrompt } from "@/lib/compilePrompt";
import { toast } from "sonner";
import { WizardStep1 } from "@/components/wizard/WizardStep1";
import { WizardStep2 } from "@/components/wizard/WizardStep2";
import { WizardStep3 } from "@/components/wizard/WizardStep3";
import { WizardStep4 } from "@/components/wizard/WizardStep4";
import { WizardStep5 } from "@/components/wizard/WizardStep5";
import { WizardStep6 } from "@/components/wizard/WizardStep6";
import { useState, useEffect } from "react";
import { GlassCard, PageHeader } from "@/components/eva";
import { saveAgentClinicConfig, type ClinicConfigClient } from "@/lib/agent-clinic-config";
import { describeError } from "@/lib/eva/conversation-errors";
import { assertAgentConfigSaved } from "@/lib/eva/campaigns/campaign-actions-client";

const steps = [
  { title: "Tipo & Conexão", component: WizardStep1 },
  { title: "Identidade", component: WizardStep2 },
  { title: "Mensagem Inicial", component: WizardStep3 },
  { title: "Qualificação", component: WizardStep4 },
  { title: "Objeções & Followup", component: WizardStep5 },
  { title: "Transferência & LLM", component: WizardStep6 },
];

const agentColumns =
  "id, name, type, llm_provider, llm_model, transfer_number, transfer_trigger, crm_enabled, crm_pipeline_id, crm_default_stage_id, crm_assignment, followup_max, followup_start_message, followup_interval_minutes, restrictions, custom_prompt_enabled, prompt_compiled";
const agentConfigColumns =
  "agent_id, ai_restrictions, agent_persona_name, company_name, segment, tone, product_service_description, welcome_message, first_prospecting_message, prospecting_messages, qualification_questions, objection_handlers, transfer_summary_template";
const clinicConfigColumns =
  "agent_id, enabled, base_url, registration_link, portal_url, required_fields, free_consult_label, scheduling_enabled, pronto_atendimento_enabled, magic_link_enabled, payment_flow, sla_minutes, pricing_rules, path1_specialty_ids, path2_specialty_ids, free_trial_enabled, free_trial_tag_name, free_trial_days, free_trial_set_expiry, keep_open_after_account";

export default function AgentWizard() {
  const { id } = useParams<{ id: string }>();
  const navigate = useNavigate();
  const {
    wizardData,
    currentStep,
    setCurrentStep,
    resetWizard,
    editingAgentId,
    loadWizardData,
    updateWizardData,
  } = useAgentStore();
  const user = useAuthStore((s) => s.user);
  const [saving, setSaving] = useState(false);
  const [loadingAgent, setLoadingAgent] = useState(false);
  const [initialLlmProvider, setInitialLlmProvider] = useState<string | null>(null);

  const isEditing = !!id;

  // Load agent data when editing
  useEffect(() => {
    if (!id) return;
    if (editingAgentId === id) return; // already loaded

    const loadAgent = async () => {
      setLoadingAgent(true);
      try {
        const { data: agent, error: agentError } = await supabase
          .from("agents")
          .select(agentColumns)
          .eq("id", id)
          .single();
        if (agentError || !agent) throw agentError || new Error("Agente não encontrado");
        setInitialLlmProvider(agent.llm_provider);

        const { data: config } = await supabase
          .from("agent_config")
          .select(agentConfigColumns)
          .eq("agent_id", id)
          .maybeSingle();

        const { data: clinicCfg } = await supabase
          .from("agent_clinic_config")
          .select(clinicConfigColumns)
          .eq("agent_id", id)
          .maybeSingle();

        const { data: pool } = await supabase
          .from("agent_devices")
          .select("device_id, weight, daily_limit, lifecycle")
          .eq("agent_id", id)
          .eq("lifecycle", "active");
        const poolIds: string[] = (pool || []).map((r: any) => r.device_id);
        const poolConfigs: Record<string, { weight: number; daily_limit: number }> = {};
        for (const r of pool || []) {
          poolConfigs[(r as any).device_id] = {
            weight: Number((r as any).weight ?? 1),
            daily_limit: Number((r as any).daily_limit ?? 200),
          };
        }

        loadWizardData(
          {
            name: agent.name,
            type: agent.type,
            device_id: poolIds[0] || "",
            device_ids: poolIds,
            device_configs: poolConfigs,

            llm_provider: agent.llm_provider,
            llm_model: agent.llm_model || "",
            llm_api_key: "",
            transfer_number: agent.transfer_number || "",
            transfer_trigger: agent.transfer_trigger || "after_all_questions",
            crm_enabled: agent.crm_enabled ?? false,
            crm_pipeline_id: agent.crm_pipeline_id || "",
            crm_default_stage_id: agent.crm_default_stage_id || "",
            crm_assignment: agent.crm_assignment === "unassigned" ? "unassigned" : "round_robin",
            followup_enabled: (agent.followup_max ?? 3) > 0,
            followup_start_message: agent.followup_start_message ?? 3,
            followup_max: (agent.followup_max ?? 3) > 0 ? (agent.followup_max ?? 3) : 3,
            followup_interval_minutes: agent.followup_interval_minutes ?? 120,
            ai_restrictions: config?.ai_restrictions || "",
            agent_persona_name: config?.agent_persona_name || "",
            company_name: config?.company_name || "",
            segment: config?.segment || "",
            tone: config?.tone || "semi-formal",
            product_service_description: config?.product_service_description || "",
            welcome_message: config?.welcome_message || "",
            first_prospecting_message: config?.first_prospecting_message || "",
            prospecting_messages:
              Array.isArray(config?.prospecting_messages) &&
              (config.prospecting_messages as string[]).length > 0
                ? (config.prospecting_messages as string[])
                : config?.first_prospecting_message
                  ? [config.first_prospecting_message]
                  : [""],
            qualification_questions: (config?.qualification_questions as any[]) || [],
            objection_handlers: (config?.objection_handlers as any[]) || [],
            transfer_summary_template: config?.transfer_summary_template || "",
            ban_triggers: agent.restrictions
              ? agent.restrictions.split(",").map((s: string) => s.trim())
              : ["para", "stop", "me tira", "não quero", "denuncia", "spam", "me bloqueia"],
            custom_prompt_enabled: (agent as any).custom_prompt_enabled ?? false,
            custom_prompt: agent.prompt_compiled || "",
            clinic_enabled: clinicCfg?.enabled ?? false,
            clinic_base_url: clinicCfg?.base_url || "",
            clinic_api_token: "", // never re-expose
            clinic_registration_link: clinicCfg?.registration_link || "",
            clinic_portal_url: (clinicCfg as any)?.portal_url || "",
            clinic_required_fields:
              Array.isArray(clinicCfg?.required_fields) &&
              (clinicCfg!.required_fields as string[]).length > 0
                ? (clinicCfg!.required_fields as string[])
                : ["name", "cpf"],
            clinic_free_consult_label: clinicCfg?.free_consult_label || "consulta grátis",
            clinic_scheduling_enabled: (clinicCfg as any)?.scheduling_enabled ?? false,
            clinic_pronto_atendimento_enabled:
              (clinicCfg as any)?.pronto_atendimento_enabled ?? false,
            clinic_magic_link_enabled: (clinicCfg as any)?.magic_link_enabled ?? false,
            clinic_payment_flow: (clinicCfg as any)?.payment_flow || "patient_link",
            clinic_sla_minutes: (clinicCfg as any)?.sla_minutes ?? 10,
            clinic_pricing_rules:
              Array.isArray((clinicCfg as any)?.pricing_rules) &&
              (clinicCfg as any).pricing_rules.length > 0
                ? (clinicCfg as any).pricing_rules
                : [
                    {
                      label: "Consultas com especialista",
                      promo_price: 99.9,
                      original_price: 149.9,
                      specialty_ids: [],
                    },
                    {
                      label: "Psicólogo e Nutricionista",
                      promo_price: 49.9,
                      original_price: 75,
                      specialty_ids: [],
                    },
                  ],
            clinic_path1_specialty_ids: Array.isArray((clinicCfg as any)?.path1_specialty_ids)
              ? (clinicCfg as any).path1_specialty_ids
              : [],
            clinic_path2_specialty_ids: Array.isArray((clinicCfg as any)?.path2_specialty_ids)
              ? (clinicCfg as any).path2_specialty_ids
              : [],
            clinic_free_trial_enabled: (clinicCfg as any)?.free_trial_enabled ?? false,
            clinic_free_trial_tag_name:
              (clinicCfg as any)?.free_trial_tag_name || "Usuário teste 7 dias",
            clinic_free_trial_days: (clinicCfg as any)?.free_trial_days ?? 7,
            clinic_free_trial_set_expiry: (clinicCfg as any)?.free_trial_set_expiry ?? true,
            clinic_keep_open_after_account: (clinicCfg as any)?.keep_open_after_account ?? false,
          },
          id,
        );
      } catch (e: any) {
        toast.error(describeError(e, "Erro ao carregar agente"));
        navigate("/fluxos?aba=agentes");
      } finally {
        setLoadingAgent(false);
      }
    };
    loadAgent();
  }, [id]);

  // Auto-inject clinic offer question when integration is enabled
  useEffect(() => {
    if (!wizardData.clinic_enabled) return;
    // No novo fluxo (agendamento / pronto atendimento), o roteamento é por menu de
    // boas-vindas — não injetar a pergunta de oferta de "consulta grátis".
    if (wizardData.clinic_scheduling_enabled || wizardData.clinic_pronto_atendimento_enabled)
      return;
    const list = wizardData.qualification_questions || [];
    const hasOffer = list.some((q: any) => q?.is_clinic_offer);
    if (hasOffer) return;
    const label = (wizardData.clinic_free_consult_label || "consulta grátis").trim();
    updateWizardData({
      qualification_questions: [
        ...list,
        {
          id: crypto.randomUUID(),
          question: `Temos ${label} de avaliação essa semana com nossa equipe. Posso reservar uma pra você?`,
          is_clinic_offer: true,
        },
      ],
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    wizardData.clinic_enabled,
    wizardData.clinic_scheduling_enabled,
    wizardData.clinic_pronto_atendimento_enabled,
  ]);

  const validateStep = (): string | null => {
    switch (currentStep) {
      case 0:
        if (!wizardData.name.trim()) return "Nome do agente é obrigatório";
        // device_id é opcional — sem dispositivo, agente fica em modo simulação
        break;
      case 1:
        if (!wizardData.agent_persona_name.trim()) return "Nome do agente persona é obrigatório";
        if (!wizardData.company_name.trim()) return "Nome da empresa é obrigatório";
        if (!wizardData.product_service_description.trim())
          return "Descrição do produto/serviço é obrigatória";
        break;
      case 2:
        if (wizardData.type === "receptive" && !wizardData.welcome_message.trim())
          return "Mensagem de boas-vindas é obrigatória";
        if (wizardData.type === "prospecting") {
          const hasMsg = wizardData.prospecting_messages.some((m) => m.trim());
          if (!hasMsg) return "Pelo menos uma variação de mensagem é obrigatória";
        }
        break;
      case 5:
        if (
          wizardData.llm_provider !== "claude" &&
          !wizardData.llm_api_key.trim() &&
          (!isEditing || initialLlmProvider !== wizardData.llm_provider)
        )
          return "API Key da LLM é obrigatória";
        if (wizardData.clinic_enabled) {
          const novoFluxo =
            wizardData.clinic_scheduling_enabled || wizardData.clinic_pronto_atendimento_enabled;
          if (!novoFluxo && !wizardData.clinic_registration_link.trim())
            return "Link de cadastro da clínica é obrigatório (fallback caso o lead prefira se cadastrar sozinho)";
        }

        break;
    }
    return null;
  };

  const handleNext = () => {
    const error = validateStep();
    if (error) {
      toast.error(error);
      return;
    }
    setCurrentStep(currentStep + 1);
  };

  const handleSave = async () => {
    if (!user) {
      toast.error("Faça login para salvar");
      return;
    }
    const error = validateStep();
    if (error) {
      toast.error(error);
      return;
    }

    const deviceIds = wizardData.device_ids || [];
    const deviceConfigs = wizardData.device_configs || {};
    const llmApiKey = wizardData.llm_api_key.trim();
    const simulationOnly = deviceIds.length === 0;

    // Multi-device conflict check: any selected device already owned by another active agent?
    if (deviceIds.length > 0) {
      const { data: conflicts } = await supabase
        .from("agent_devices")
        .select("device_id, lifecycle, agents!inner(id, name, status, type)")
        .in("device_id", deviceIds)
        .neq("agent_id", isEditing ? id! : "00000000-0000-0000-0000-000000000000");

      const activeConflict = (conflicts || []).find(
        (row: any) =>
          row.lifecycle === "active" &&
          row.agents?.status === "active" &&
          row.agents?.type === wizardData.type,
      );
      if (activeConflict) {
        toast.error(
          `Dispositivo já vinculado a outro agente ativo: ${(activeConflict as any).agents?.name}`,
        );
        return;
      }
    }

    setSaving(true);
    let targetAgentId: string | null = null;
    try {
      const prompt =
        wizardData.custom_prompt_enabled && wizardData.custom_prompt.trim()
          ? wizardData.custom_prompt
          : compileAgentPrompt(wizardData);

      if (isEditing) {
        // Update existing agent
        const agentUpdate = {
          name: wizardData.name,
          type: wizardData.type,
          status: simulationOnly ? ("paused" as const) : ("active" as const),
          llm_provider: wizardData.llm_provider,
          llm_model: wizardData.llm_model,
          prompt_compiled: prompt,
          custom_prompt_enabled: wizardData.custom_prompt_enabled,
          restrictions: wizardData.ai_restrictions || null,
          transfer_number: wizardData.transfer_number || null,
          transfer_trigger: wizardData.transfer_trigger || null,
          crm_enabled: wizardData.crm_enabled,
          crm_pipeline_id: wizardData.crm_enabled ? wizardData.crm_pipeline_id || null : null,
          crm_default_stage_id: wizardData.crm_enabled
            ? wizardData.crm_default_stage_id || null
            : null,
          crm_assignment: wizardData.crm_assignment,
          followup_start_message: wizardData.followup_start_message,
          followup_max: wizardData.followup_enabled ? wizardData.followup_max : 0,
          followup_interval_minutes: wizardData.followup_interval_minutes,
        };
        const { data: savedAgent, error: agentError } = await supabase
          .from("agents")
          .update(agentUpdate)
          .eq("id", id!)
          .select("id");

        if (agentError) throw agentError;
        // A policy de agents só deixa o criador atualizar; para outro usuário o UPDATE altera 0 linhas.
        assertAgentConfigSaved(savedAgent);

        const { data: savedConfig, error: configError } = await supabase
          .from("agent_config")
          .update({
            agent_persona_name: wizardData.agent_persona_name,
            company_name: wizardData.company_name,
            segment: wizardData.segment || null,
            tone: wizardData.tone,
            product_service_description: wizardData.product_service_description,
            welcome_message: wizardData.welcome_message || null,
            first_prospecting_message:
              wizardData.prospecting_messages[0] || wizardData.first_prospecting_message || null,
            prospecting_messages: wizardData.prospecting_messages.filter((m) => m.trim()),
            ai_restrictions: wizardData.ai_restrictions || null,
            qualification_questions: wizardData.qualification_questions,
            objection_handlers: wizardData.objection_handlers,
            transfer_summary_template: wizardData.transfer_summary_template || null,
          })
          .eq("agent_id", id!)
          .select("agent_id");

        if (configError) throw configError;
        assertAgentConfigSaved(savedConfig);

        targetAgentId = id!;
      } else {
        // Create new agent
        const { data: agentData, error: agentError } = await supabase
          .from("agents")
          .insert({
            user_id: user.id,
            name: wizardData.name,
            type: wizardData.type,
            status: simulationOnly ? "paused" : "active",

            llm_provider: wizardData.llm_provider,
            llm_model: wizardData.llm_model,
            prompt_compiled: prompt,
            custom_prompt_enabled: wizardData.custom_prompt_enabled,
            restrictions: wizardData.ai_restrictions || null,
            transfer_number: wizardData.transfer_number || null,
            transfer_trigger: wizardData.transfer_trigger || null,
            crm_enabled: wizardData.crm_enabled,
            crm_pipeline_id: wizardData.crm_enabled ? wizardData.crm_pipeline_id || null : null,
            crm_default_stage_id: wizardData.crm_enabled
              ? wizardData.crm_default_stage_id || null
              : null,
            crm_assignment: wizardData.crm_assignment,
            followup_start_message: wizardData.followup_start_message,
            followup_max: wizardData.followup_enabled ? wizardData.followup_max : 0,
            followup_interval_minutes: wizardData.followup_interval_minutes,
          })
          .select("id")
          .single();

        if (agentError) throw agentError;

        const { error: configError } = await supabase.from("agent_config").insert({
          agent_id: agentData.id,
          agent_persona_name: wizardData.agent_persona_name,
          company_name: wizardData.company_name,
          segment: wizardData.segment || null,
          tone: wizardData.tone,
          product_service_description: wizardData.product_service_description,
          welcome_message: wizardData.welcome_message || null,
          first_prospecting_message:
            wizardData.prospecting_messages[0] || wizardData.first_prospecting_message || null,
          prospecting_messages: wizardData.prospecting_messages.filter((m) => m.trim()),
          ai_restrictions: wizardData.ai_restrictions || null,
          qualification_questions: wizardData.qualification_questions,
          objection_handlers: wizardData.objection_handlers,
          transfer_summary_template: wizardData.transfer_summary_template || null,
        });

        if (configError) throw configError;

        targetAgentId = agentData.id;
      }

      if (targetAgentId && llmApiKey) {
        const { error: credentialError } = await supabase.functions.invoke("agent-credentials", {
          body: { agent_id: targetAgentId, llm_api_key: llmApiKey },
        });
        if (credentialError) throw credentialError;
      }

      // Save clinic config (uses targetAgentId set in branches above)
      if (targetAgentId) {
        const clinicPayload: any = {
          enabled: wizardData.clinic_enabled,
          registration_link: wizardData.clinic_registration_link || null,
          portal_url: wizardData.clinic_portal_url || null,
          required_fields: wizardData.clinic_required_fields || ["name", "cpf"],
          free_consult_label: wizardData.clinic_free_consult_label || "consulta grátis",
          scheduling_enabled: wizardData.clinic_scheduling_enabled,
          pronto_atendimento_enabled: wizardData.clinic_pronto_atendimento_enabled,
          magic_link_enabled: wizardData.clinic_magic_link_enabled,
          payment_flow: wizardData.clinic_payment_flow || "patient_link",
          sla_minutes: wizardData.clinic_sla_minutes ?? 10,
          pricing_rules: wizardData.clinic_pricing_rules,
          path1_specialty_ids: wizardData.clinic_path1_specialty_ids,
          path2_specialty_ids: wizardData.clinic_path2_specialty_ids,
          free_trial_enabled: wizardData.clinic_free_trial_enabled,
          free_trial_tag_name: wizardData.clinic_free_trial_tag_name,
          free_trial_days: wizardData.clinic_free_trial_days ?? 7,
          free_trial_set_expiry: wizardData.clinic_free_trial_set_expiry,
          keep_open_after_account: wizardData.clinic_keep_open_after_account,
        };

        const { error: clinicError } = await saveAgentClinicConfig(
          supabase as unknown as ClinicConfigClient,
          targetAgentId,
          clinicPayload,
        );
        if (clinicError) throw clinicError;
      }

      // Sync the complete pool atomically. Removed devices with historical
      // conversations remain in draining mode so inbound replies keep working.
      if (targetAgentId) {
        const requestedDevices = deviceIds.map((deviceId) => {
          const config = deviceConfigs[deviceId] || { weight: 1, daily_limit: 200 };
          return {
            device_id: deviceId,
            weight: config.weight,
            daily_limit: config.daily_limit,
          };
        });
        const { error: poolError } = await supabase.rpc("save_agent_device_pool", {
          p_agent_id: targetAgentId,
          p_devices: requestedDevices,
        });
        if (poolError) throw poolError;
      }

      toast.success(
        isEditing
          ? simulationOnly
            ? "Agente atualizado (modo simulação — sem dispositivo)"
            : "Agente atualizado com sucesso!"
          : simulationOnly
            ? "Agente criado em modo simulação (sem dispositivo)"
            : "Agente criado com sucesso!",
      );
      resetWizard();
      navigate("/fluxos?aba=agentes");
    } catch (e: any) {
      toast.error(describeError(e, "Erro ao salvar agente"));
    } finally {
      setSaving(false);
    }
  };

  if (loadingAgent) {
    return (
      <div className="flex justify-center py-12">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </div>
    );
  }

  const StepComponent = steps[currentStep].component;

  return (
    <div className="mx-auto max-w-3xl space-y-6">
      <PageHeader
        eyebrow="Orquestração inteligente"
        title={isEditing ? "Editar agente" : "Novo agente"}
        description="Configure identidade, qualificação, automações e dispositivos em um fluxo seguro."
        meta={[
          { label: "Etapa", value: `${currentStep + 1} de ${steps.length}`, tone: "info" },
          { label: "Configuração", value: steps[currentStep].title },
        ]}
      />

      {/* Stepper */}
      <GlassCard className="p-4 sm:p-5">
        <div className="flex w-full items-center" aria-label="Etapas de configuração do agente">
          {steps.map((step, i) => (
            <div key={step.title} className="flex flex-1 items-center last:flex-none">
              <button
                type="button"
                onClick={() => setCurrentStep(i)}
                aria-current={i === currentStep ? "step" : undefined}
                aria-label={`Etapa ${i + 1}: ${step.title}`}
                className="group flex cursor-pointer flex-col items-center gap-1.5 rounded-xl focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
              >
                <div
                  className={`flex h-8 w-8 items-center justify-center rounded-full text-sm font-semibold transition-all ${
                    i === currentStep
                      ? "bg-primary text-primary-foreground ring-4 ring-primary/20"
                      : i < currentStep
                        ? "bg-primary/20 text-primary group-hover:bg-primary/30"
                        : "bg-muted text-muted-foreground group-hover:bg-muted/80"
                  }`}
                >
                  {i < currentStep ? <Check className="h-4 w-4" /> : i + 1}
                </div>
                <span
                  className={`hidden max-w-[80px] truncate text-center text-xs transition-colors md:block ${
                    i === currentStep
                      ? "font-medium text-primary"
                      : i < currentStep
                        ? "text-primary/70"
                        : "text-muted-foreground"
                  }`}
                >
                  {step.title}
                </span>
              </button>
              {i < steps.length - 1 && (
                <div
                  aria-hidden="true"
                  className={`mx-2 h-0.5 flex-1 rounded-full transition-colors ${
                    i < currentStep ? "bg-primary/40" : "bg-muted"
                  }`}
                />
              )}
            </div>
          ))}
        </div>
      </GlassCard>

      <StepComponent />

      <div className="flex justify-between pt-4">
        <div className="flex gap-2">
          <Button
            variant="outline"
            onClick={() => {
              resetWizard();
              navigate("/fluxos?aba=agentes");
            }}
          >
            Cancelar
          </Button>
          {currentStep > 0 && (
            <Button variant="outline" onClick={() => setCurrentStep(currentStep - 1)}>
              Voltar
            </Button>
          )}
        </div>
        {currentStep < steps.length - 1 ? (
          <Button onClick={handleNext}>Próximo</Button>
        ) : (
          <Button onClick={handleSave} disabled={saving}>
            {saving ? "Salvando..." : isEditing ? "Salvar Alterações" : "Salvar e Gerar Prompt"}
          </Button>
        )}
      </div>
    </div>
  );
}
