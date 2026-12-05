import { create } from "zustand";

interface AgentWizardData {
  // Step 1
  name: string;
  type: "receptive" | "prospecting";
  device_id: string; // legado — não usado no save
  device_ids: string[];
  device_configs: Record<string, { weight: number; daily_limit: number }>;

  // Step 2
  agent_persona_name: string;
  company_name: string;
  segment: string;
  tone: "formal" | "semi-formal" | "casual";
  product_service_description: string;
  ai_restrictions: string;
  // Step 3
  welcome_message: string;
  first_prospecting_message: string;
  prospecting_messages: string[];
  // Step 4
  qualification_questions: Array<{
    id: string;
    question: string;
    is_clinic_offer?: boolean;
    media?: {
      offer_message: string;
      file_url: string;
      file_name: string;
      file_type: "image" | "audio" | "document" | "video";
      send_condition: "positive_response" | "always" | "explicit_yes";
    };
  }>;
  // Step 5
  objection_handlers: Array<{ objection: string; response: string }>;
  followup_enabled: boolean;
  followup_start_message: number;
  followup_max: number;
  followup_interval_minutes: number;
  ban_triggers: string[];
  // Step 6
  transfer_number: string;
  transfer_trigger: string;
  transfer_summary_template: string;
  crm_enabled: boolean;
  crm_pipeline_id: string;
  crm_default_stage_id: string;
  crm_assignment: "round_robin" | "unassigned";
  llm_provider: "claude" | "openai" | "deepseek";
  llm_model: string;
  llm_api_key: string;
  // Advanced
  custom_prompt_enabled: boolean;
  custom_prompt: string;
  // Clinic (LSX Medical)
  clinic_enabled: boolean;
  clinic_base_url: string;
  clinic_api_token: string;
  clinic_registration_link: string;
  clinic_portal_url: string;
  clinic_required_fields: string[];
  clinic_free_consult_label: string;
  // Clinic — MobMedical scheduling / pronto atendimento (Caminho 1 e 2)
  clinic_scheduling_enabled: boolean; // Caminho 1: agendar com especialista (venda)
  clinic_pronto_atendimento_enabled: boolean; // Caminho 2: pronto atendimento (magic link)
  clinic_magic_link_enabled: boolean; // permite gerar magic link (login-patient)
  clinic_payment_flow: string; // 'patient_link' por enquanto
  clinic_sla_minutes: number; // "em até X minutos"
  clinic_pricing_rules: Array<{
    label: string;
    promo_price: number;
    original_price: number;
    specialty_ids: Array<number | string>;
  }>;
  clinic_path1_specialty_ids: Array<number | string>;
  clinic_path2_specialty_ids: Array<number | string>;
  // Clinic — fluxo de teste grátis (free trial)
  clinic_free_trial_enabled: boolean;
  clinic_free_trial_tag_name: string;
  clinic_free_trial_days: number;
  clinic_free_trial_set_expiry: boolean;
  clinic_keep_open_after_account: boolean;
}

interface AgentStore {
  wizardData: AgentWizardData;
  editingAgentId: string | null;
  currentStep: number;
  setCurrentStep: (step: number) => void;
  updateWizardData: (data: Partial<AgentWizardData>) => void;
  loadWizardData: (data: Partial<AgentWizardData>, agentId: string) => void;
  resetWizard: () => void;
}

const initialWizardData: AgentWizardData = {
  name: "",
  type: "receptive",
  device_id: "",
  device_ids: [],
  device_configs: {},

  agent_persona_name: "",
  company_name: "",
  segment: "",
  tone: "semi-formal",
  product_service_description: "",
  ai_restrictions: "",
  welcome_message:
    "Olá {{nome_contato}}! 👋 Sou {{nome_agente}} da {{empresa}}. Como posso te ajudar hoje?",
  first_prospecting_message:
    "Olá {{nome_contato}}! 👋 Sou {{nome_agente}} da {{empresa}}. Tudo bem?",
  prospecting_messages: ["Olá {{nome_contato}}! 👋 Sou {{nome_agente}} da {{empresa}}. Tudo bem?"],
  qualification_questions: [],
  objection_handlers: [
    {
      objection: "Não tenho interesse",
      response: "Entendo perfeitamente! Caso mude de ideia, estou à disposição. 😊",
    },
    {
      objection: "Já tenho fornecedor",
      response: "Legal! Ter opções é sempre bom. Posso te mostrar nosso diferencial?",
    },
    {
      objection: "Tá caro",
      response: "Compreendo! Vamos ver como podemos adequar à sua realidade?",
    },
  ],
  followup_enabled: true,
  followup_start_message: 3,
  followup_max: 3,
  followup_interval_minutes: 120,
  ban_triggers: ["para", "stop", "me tira", "não quero", "denuncia", "spam", "me bloqueia"],
  transfer_number: "",
  transfer_trigger: "after_all_questions",
  transfer_summary_template:
    "📋 *Resumo do Lead*\n\n👤 Nome: {{nome_contato}}\n📱 Telefone: {{telefone}}\n📅 Data: {{data}}\n\n{{perguntas_respostas}}",
  crm_enabled: false,
  crm_pipeline_id: "",
  crm_default_stage_id: "",
  crm_assignment: "round_robin",
  llm_provider: "openai",
  llm_model: "gpt-6-luna",
  llm_api_key: "",
  custom_prompt_enabled: false,
  custom_prompt: "",
  clinic_enabled: false,
  clinic_base_url: "",
  clinic_api_token: "",
  clinic_registration_link: "",
  clinic_portal_url: "",
  clinic_required_fields: ["name", "cpf"],
  clinic_free_consult_label: "consulta grátis",
  clinic_scheduling_enabled: false,
  clinic_pronto_atendimento_enabled: false,
  clinic_magic_link_enabled: false,
  clinic_payment_flow: "patient_link",
  clinic_sla_minutes: 10,
  clinic_pricing_rules: [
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
  clinic_path1_specialty_ids: [],
  clinic_path2_specialty_ids: [],
  // Clinic — fluxo de teste grátis (free trial)
  clinic_free_trial_enabled: false,
  clinic_free_trial_tag_name: "Usuário teste 7 dias",
  clinic_free_trial_days: 7,
  clinic_free_trial_set_expiry: true,
  clinic_keep_open_after_account: false,
};

export const useAgentStore = create<AgentStore>((set) => ({
  wizardData: { ...initialWizardData },
  editingAgentId: null,
  currentStep: 0,
  setCurrentStep: (step) => set({ currentStep: step }),
  updateWizardData: (data) =>
    set((state) => ({
      wizardData: { ...state.wizardData, ...data },
    })),
  loadWizardData: (data, agentId) =>
    set({
      wizardData: { ...initialWizardData, ...data },
      editingAgentId: agentId,
      currentStep: 0,
    }),
  resetWizard: () =>
    set({ wizardData: { ...initialWizardData }, editingAgentId: null, currentStep: 0 }),
}));
