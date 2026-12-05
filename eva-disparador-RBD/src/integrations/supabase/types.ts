export type Json = string | number | boolean | null | { [key: string]: Json | undefined } | Json[];

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.5";
  };
  public: {
    Tables: {
      activity_templates: {
        Row: {
          created_at: string;
          icon: string;
          id: string;
          is_active: boolean;
          position: number;
          title: string;
          updated_at: string;
        };
        Insert: {
          created_at?: string;
          icon?: string;
          id?: string;
          is_active?: boolean;
          position?: number;
          title: string;
          updated_at?: string;
        };
        Update: {
          created_at?: string;
          icon?: string;
          id?: string;
          is_active?: boolean;
          position?: number;
          title?: string;
          updated_at?: string;
        };
        Relationships: [];
      };
      agent_clinic_config: {
        Row: {
          agent_id: string;
          api_token: string | null;
          base_url: string | null;
          created_at: string;
          enabled: boolean;
          free_consult_label: string | null;
          free_trial_days: number;
          free_trial_enabled: boolean;
          free_trial_set_expiry: boolean;
          free_trial_tag_name: string;
          id: string;
          keep_open_after_account: boolean;
          magic_link_enabled: boolean;
          path1_specialty_ids: Json;
          path2_specialty_ids: Json;
          payment_flow: string;
          portal_url: string | null;
          pricing_rules: Json;
          pronto_atendimento_enabled: boolean;
          registration_link: string | null;
          required_fields: Json;
          scheduling_enabled: boolean;
          sla_minutes: number;
          updated_at: string;
        };
        Insert: {
          agent_id: string;
          api_token?: string | null;
          base_url?: string | null;
          created_at?: string;
          enabled?: boolean;
          free_consult_label?: string | null;
          free_trial_days?: number;
          free_trial_enabled?: boolean;
          free_trial_set_expiry?: boolean;
          free_trial_tag_name?: string;
          id?: string;
          keep_open_after_account?: boolean;
          magic_link_enabled?: boolean;
          path1_specialty_ids?: Json;
          path2_specialty_ids?: Json;
          payment_flow?: string;
          portal_url?: string | null;
          pricing_rules?: Json;
          pronto_atendimento_enabled?: boolean;
          registration_link?: string | null;
          required_fields?: Json;
          scheduling_enabled?: boolean;
          sla_minutes?: number;
          updated_at?: string;
        };
        Update: {
          agent_id?: string;
          api_token?: string | null;
          base_url?: string | null;
          created_at?: string;
          enabled?: boolean;
          free_consult_label?: string | null;
          free_trial_days?: number;
          free_trial_enabled?: boolean;
          free_trial_set_expiry?: boolean;
          free_trial_tag_name?: string;
          id?: string;
          keep_open_after_account?: boolean;
          magic_link_enabled?: boolean;
          path1_specialty_ids?: Json;
          path2_specialty_ids?: Json;
          payment_flow?: string;
          portal_url?: string | null;
          pricing_rules?: Json;
          pronto_atendimento_enabled?: boolean;
          registration_link?: string | null;
          required_fields?: Json;
          scheduling_enabled?: boolean;
          sla_minutes?: number;
          updated_at?: string;
        };
        Relationships: [
          {
            foreignKeyName: "agent_clinic_config_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: true;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
        ];
      };
      agent_config: {
        Row: {
          agent_id: string;
          agent_persona_name: string | null;
          ai_restrictions: string | null;
          company_name: string | null;
          created_at: string;
          first_prospecting_message: string | null;
          id: string;
          objection_handlers: Json | null;
          product_service_description: string | null;
          prospecting_messages: Json | null;
          qualification_questions: Json | null;
          segment: string | null;
          tone: Database["public"]["Enums"]["tone_type"];
          transfer_summary_template: string | null;
          updated_at: string;
          welcome_message: string | null;
        };
        Insert: {
          agent_id: string;
          agent_persona_name?: string | null;
          ai_restrictions?: string | null;
          company_name?: string | null;
          created_at?: string;
          first_prospecting_message?: string | null;
          id?: string;
          objection_handlers?: Json | null;
          product_service_description?: string | null;
          prospecting_messages?: Json | null;
          qualification_questions?: Json | null;
          segment?: string | null;
          tone?: Database["public"]["Enums"]["tone_type"];
          transfer_summary_template?: string | null;
          updated_at?: string;
          welcome_message?: string | null;
        };
        Update: {
          agent_id?: string;
          agent_persona_name?: string | null;
          ai_restrictions?: string | null;
          company_name?: string | null;
          created_at?: string;
          first_prospecting_message?: string | null;
          id?: string;
          objection_handlers?: Json | null;
          product_service_description?: string | null;
          prospecting_messages?: Json | null;
          qualification_questions?: Json | null;
          segment?: string | null;
          tone?: Database["public"]["Enums"]["tone_type"];
          transfer_summary_template?: string | null;
          updated_at?: string;
          welcome_message?: string | null;
        };
        Relationships: [
          {
            foreignKeyName: "agent_config_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
        ];
      };
      agent_devices: {
        Row: {
          agent_id: string;
          created_at: string;
          daily_limit: number;
          device_id: string;
          id: string;
          lifecycle: string;
          updated_at: string;
          weight: number;
        };
        Insert: {
          agent_id: string;
          created_at?: string;
          daily_limit?: number;
          device_id: string;
          id?: string;
          lifecycle?: string;
          updated_at?: string;
          weight?: number;
        };
        Update: {
          agent_id?: string;
          created_at?: string;
          daily_limit?: number;
          device_id?: string;
          id?: string;
          lifecycle?: string;
          updated_at?: string;
          weight?: number;
        };
        Relationships: [
          {
            foreignKeyName: "agent_devices_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "agent_devices_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      agent_integrations: {
        Row: {
          agent_id: string;
          config: Json;
          created_at: string;
          enabled: boolean;
          id: string;
          provider: string;
          updated_at: string;
        };
        Insert: {
          agent_id: string;
          config?: Json;
          created_at?: string;
          enabled?: boolean;
          id?: string;
          provider: string;
          updated_at?: string;
        };
        Update: {
          agent_id?: string;
          config?: Json;
          created_at?: string;
          enabled?: boolean;
          id?: string;
          provider?: string;
          updated_at?: string;
        };
        Relationships: [
          {
            foreignKeyName: "agent_integrations_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
        ];
      };
      agent_message_jobs: {
        Row: {
          agent_id: string;
          attempt_count: number;
          claim_token: string | null;
          claimed_at: string | null;
          conversation_id: string;
          created_at: string;
          device_id: string | null;
          error_category: string | null;
          id: string;
          incoming_message_id: string;
          next_attempt_at: string;
          safe_error: string | null;
          status: string;
          updated_at: string;
        };
        Insert: {
          agent_id: string;
          attempt_count?: number;
          claim_token?: string | null;
          claimed_at?: string | null;
          conversation_id: string;
          created_at?: string;
          device_id?: string | null;
          error_category?: string | null;
          id?: string;
          incoming_message_id: string;
          next_attempt_at?: string;
          safe_error?: string | null;
          status?: string;
          updated_at?: string;
        };
        Update: {
          agent_id?: string;
          attempt_count?: number;
          claim_token?: string | null;
          claimed_at?: string | null;
          conversation_id?: string;
          created_at?: string;
          device_id?: string | null;
          error_category?: string | null;
          id?: string;
          incoming_message_id?: string;
          next_attempt_at?: string;
          safe_error?: string | null;
          status?: string;
          updated_at?: string;
        };
        Relationships: [
          {
            foreignKeyName: "agent_message_jobs_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "agent_message_jobs_conversation_id_fkey";
            columns: ["conversation_id"];
            isOneToOne: false;
            referencedRelation: "conversations";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "agent_message_jobs_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "agent_message_jobs_incoming_message_id_fkey";
            columns: ["incoming_message_id"];
            isOneToOne: true;
            referencedRelation: "messages";
            referencedColumns: ["id"];
          },
        ];
      };
      agents: {
        Row: {
          created_at: string;
          crm_assignment: string;
          crm_default_stage_id: string | null;
          crm_enabled: boolean;
          crm_pipeline_id: string | null;
          custom_prompt_enabled: boolean;
          followup_interval_minutes: number | null;
          followup_max: number | null;
          followup_start_message: number | null;
          id: string;
          llm_api_key: string | null;
          llm_model: string | null;
          llm_provider: Database["public"]["Enums"]["llm_provider"];
          name: string;
          prompt_compiled: string | null;
          restrictions: string | null;
          status: Database["public"]["Enums"]["agent_status"];
          transfer_number: string | null;
          transfer_trigger: string | null;
          type: Database["public"]["Enums"]["agent_type"];
          updated_at: string;
          user_id: string;
        };
        Insert: {
          created_at?: string;
          crm_assignment?: string;
          crm_default_stage_id?: string | null;
          crm_enabled?: boolean;
          crm_pipeline_id?: string | null;
          custom_prompt_enabled?: boolean;
          followup_interval_minutes?: number | null;
          followup_max?: number | null;
          followup_start_message?: number | null;
          id?: string;
          llm_api_key?: string | null;
          llm_model?: string | null;
          llm_provider?: Database["public"]["Enums"]["llm_provider"];
          name: string;
          prompt_compiled?: string | null;
          restrictions?: string | null;
          status?: Database["public"]["Enums"]["agent_status"];
          transfer_number?: string | null;
          transfer_trigger?: string | null;
          type?: Database["public"]["Enums"]["agent_type"];
          updated_at?: string;
          user_id: string;
        };
        Update: {
          created_at?: string;
          crm_assignment?: string;
          crm_default_stage_id?: string | null;
          crm_enabled?: boolean;
          crm_pipeline_id?: string | null;
          custom_prompt_enabled?: boolean;
          followup_interval_minutes?: number | null;
          followup_max?: number | null;
          followup_start_message?: number | null;
          id?: string;
          llm_api_key?: string | null;
          llm_model?: string | null;
          llm_provider?: Database["public"]["Enums"]["llm_provider"];
          name?: string;
          prompt_compiled?: string | null;
          restrictions?: string | null;
          status?: Database["public"]["Enums"]["agent_status"];
          transfer_number?: string | null;
          transfer_trigger?: string | null;
          type?: Database["public"]["Enums"]["agent_type"];
          updated_at?: string;
          user_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "agents_crm_default_stage_id_fkey";
            columns: ["crm_default_stage_id"];
            isOneToOne: false;
            referencedRelation: "pipeline_stages";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "agents_crm_pipeline_id_fkey";
            columns: ["crm_pipeline_id"];
            isOneToOne: false;
            referencedRelation: "pipelines";
            referencedColumns: ["id"];
          },
        ];
      };
      ai_reports: {
        Row: {
          created_at: string;
          error: string | null;
          id: string;
          input_summary: Json;
          model: string;
          output_markdown: string | null;
          period_end: string;
          period_start: string;
          scope: string[];
          status: string;
          title: string;
          token_usage: Json | null;
          updated_at: string;
          user_id: string;
        };
        Insert: {
          created_at?: string;
          error?: string | null;
          id?: string;
          input_summary?: Json;
          model?: string;
          output_markdown?: string | null;
          period_end: string;
          period_start: string;
          scope?: string[];
          status?: string;
          title: string;
          token_usage?: Json | null;
          updated_at?: string;
          user_id: string;
        };
        Update: {
          created_at?: string;
          error?: string | null;
          id?: string;
          input_summary?: Json;
          model?: string;
          output_markdown?: string | null;
          period_end?: string;
          period_start?: string;
          scope?: string[];
          status?: string;
          title?: string;
          token_usage?: Json | null;
          updated_at?: string;
          user_id?: string;
        };
        Relationships: [];
      };
      appointments: {
        Row: {
          agent_id: string;
          clinic_name: string | null;
          confirmed_at: string | null;
          confirmed_via: string | null;
          contact_name: string | null;
          contact_number: string;
          conversation_id: string | null;
          created_at: string;
          erp_last_error: string | null;
          erp_sync_status: string;
          device_id: string | null;
          end_time: string | null;
          external_id: string | null;
          id: string;
          reminder_24h_sent_at: string | null;
          reminder_24h_status: Database["public"]["Enums"]["reminder_status"];
          reminder_2h_sent_at: string | null;
          reminder_2h_status: Database["public"]["Enums"]["reminder_status"];
          specialty_name: string | null;
          start_time: string;
          status: Database["public"]["Enums"]["appointment_status"];
          updated_at: string;
          user_id: string;
        };
        Insert: {
          agent_id: string;
          clinic_name?: string | null;
          confirmed_at?: string | null;
          confirmed_via?: string | null;
          contact_name?: string | null;
          contact_number: string;
          conversation_id?: string | null;
          created_at?: string;
          erp_last_error?: string | null;
          erp_sync_status?: string;
          device_id?: string | null;
          end_time?: string | null;
          external_id?: string | null;
          id?: string;
          reminder_24h_sent_at?: string | null;
          reminder_24h_status?: Database["public"]["Enums"]["reminder_status"];
          reminder_2h_sent_at?: string | null;
          reminder_2h_status?: Database["public"]["Enums"]["reminder_status"];
          specialty_name?: string | null;
          start_time: string;
          status?: Database["public"]["Enums"]["appointment_status"];
          updated_at?: string;
          user_id: string;
        };
        Update: {
          agent_id?: string;
          clinic_name?: string | null;
          confirmed_at?: string | null;
          confirmed_via?: string | null;
          contact_name?: string | null;
          contact_number?: string;
          conversation_id?: string | null;
          created_at?: string;
          erp_last_error?: string | null;
          erp_sync_status?: string;
          device_id?: string | null;
          end_time?: string | null;
          external_id?: string | null;
          id?: string;
          reminder_24h_sent_at?: string | null;
          reminder_24h_status?: Database["public"]["Enums"]["reminder_status"];
          reminder_2h_sent_at?: string | null;
          reminder_2h_status?: Database["public"]["Enums"]["reminder_status"];
          specialty_name?: string | null;
          start_time?: string;
          status?: Database["public"]["Enums"]["appointment_status"];
          updated_at?: string;
          user_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "appointments_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "appointments_conversation_id_fkey";
            columns: ["conversation_id"];
            isOneToOne: false;
            referencedRelation: "conversations";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "appointments_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      blacklist: {
        Row: {
          created_at: string | null;
          device_id: string | null;
          id: string;
          label: string | null;
          phone: string;
          user_id: string;
        };
        Insert: {
          created_at?: string | null;
          device_id?: string | null;
          id?: string;
          label?: string | null;
          phone: string;
          user_id: string;
        };
        Update: {
          created_at?: string | null;
          device_id?: string | null;
          id?: string;
          label?: string | null;
          phone?: string;
          user_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "blacklist_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      blast_campaigns: {
        Row: {
          agent_id: string;
          batch_size: number;
          completed_at: string | null;
          created_at: string;
          device_id: string | null;
          error_count: number;
          error_message: string | null;
          id: string;
          interval_seconds: number;
          name: string;
          scheduled_at: string | null;
          sent_count: number;
          started_at: string | null;
          status: Database["public"]["Enums"]["campaign_status"];
          total_contacts: number;
          user_id: string;
        };
        Insert: {
          agent_id: string;
          batch_size?: number;
          completed_at?: string | null;
          created_at?: string;
          device_id?: string | null;
          error_count?: number;
          error_message?: string | null;
          id?: string;
          interval_seconds?: number;
          name: string;
          scheduled_at?: string | null;
          sent_count?: number;
          started_at?: string | null;
          status?: Database["public"]["Enums"]["campaign_status"];
          total_contacts?: number;
          user_id: string;
        };
        Update: {
          agent_id?: string;
          batch_size?: number;
          completed_at?: string | null;
          created_at?: string;
          device_id?: string | null;
          error_count?: number;
          error_message?: string | null;
          id?: string;
          interval_seconds?: number;
          name?: string;
          scheduled_at?: string | null;
          sent_count?: number;
          started_at?: string | null;
          status?: Database["public"]["Enums"]["campaign_status"];
          total_contacts?: number;
          user_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "blast_campaigns_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "blast_campaigns_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      blast_contacts: {
        Row: {
          attempt_count: number;
          campaign_id: string;
          claim_token: string | null;
          claimed_at: string | null;
          created_at: string;
          custom_vars: Json | null;
          error_message: string | null;
          id: string;
          metadata: Json | null;
          name: string | null;
          next_attempt_at: string | null;
          phone: string;
          provider_message_id: string | null;
          sent_at: string | null;
          sent_device_id: string | null;
          status: Database["public"]["Enums"]["contact_status"];
          last_attempt_at: string | null;
        };
        Insert: {
          attempt_count?: number;
          campaign_id: string;
          claim_token?: string | null;
          claimed_at?: string | null;
          created_at?: string;
          custom_vars?: Json | null;
          error_message?: string | null;
          id?: string;
          metadata?: Json | null;
          name?: string | null;
          next_attempt_at?: string | null;
          phone: string;
          provider_message_id?: string | null;
          sent_at?: string | null;
          sent_device_id?: string | null;
          status?: Database["public"]["Enums"]["contact_status"];
          last_attempt_at?: string | null;
        };
        Update: {
          attempt_count?: number;
          campaign_id?: string;
          claim_token?: string | null;
          claimed_at?: string | null;
          created_at?: string;
          custom_vars?: Json | null;
          error_message?: string | null;
          id?: string;
          metadata?: Json | null;
          name?: string | null;
          next_attempt_at?: string | null;
          phone?: string;
          provider_message_id?: string | null;
          sent_at?: string | null;
          sent_device_id?: string | null;
          status?: Database["public"]["Enums"]["contact_status"];
          last_attempt_at?: string | null;
        };
        Relationships: [
          {
            foreignKeyName: "blast_contacts_campaign_id_fkey";
            columns: ["campaign_id"];
            isOneToOne: false;
            referencedRelation: "blast_campaigns";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "blast_contacts_sent_device_id_fkey";
            columns: ["sent_device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      blast_delivery_attempts: {
        Row: {
          campaign_id: string;
          contact_id: string;
          created_at: string;
          device_id: string | null;
          error_category: string | null;
          http_status: number | null;
          id: string;
          outcome: string;
          provider_code: string | null;
          provider_message_id: string | null;
          request_id: string;
          safe_message: string | null;
        };
        Insert: {
          campaign_id: string;
          contact_id: string;
          created_at?: string;
          device_id?: string | null;
          error_category?: string | null;
          http_status?: number | null;
          id?: string;
          outcome: string;
          provider_code?: string | null;
          provider_message_id?: string | null;
          request_id?: string;
          safe_message?: string | null;
        };
        Update: {
          campaign_id?: string;
          contact_id?: string;
          created_at?: string;
          device_id?: string | null;
          error_category?: string | null;
          http_status?: number | null;
          id?: string;
          outcome?: string;
          provider_code?: string | null;
          provider_message_id?: string | null;
          request_id?: string;
          safe_message?: string | null;
        };
        Relationships: [
          {
            foreignKeyName: "blast_delivery_attempts_campaign_id_fkey";
            columns: ["campaign_id"];
            isOneToOne: false;
            referencedRelation: "blast_campaigns";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "blast_delivery_attempts_contact_id_fkey";
            columns: ["contact_id"];
            isOneToOne: false;
            referencedRelation: "blast_contacts";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "blast_delivery_attempts_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      chip_warmups: {
        Row: {
          created_at: string;
          empresa_id: string | null;
          id: string;
          instance_name: string | null;
          provider: string;
          status: string;
          user_id: string;
        };
        Insert: {
          created_at?: string;
          empresa_id?: string | null;
          id?: string;
          instance_name?: string | null;
          provider: string;
          status?: string;
          user_id: string;
        };
        Update: {
          created_at?: string;
          empresa_id?: string | null;
          id?: string;
          instance_name?: string | null;
          provider?: string;
          status?: string;
          user_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "chip_warmups_empresa_id_fkey";
            columns: ["empresa_id"];
            isOneToOne: false;
            referencedRelation: "crm_empresas";
            referencedColumns: ["id"];
          },
        ];
      };
      client_device_access: {
        Row: {
          created_at: string;
          device_id: string;
          user_id: string;
        };
        Insert: {
          created_at?: string;
          device_id: string;
          user_id: string;
        };
        Update: {
          created_at?: string;
          device_id?: string;
          user_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "client_device_access_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      conversations: {
        Row: {
          agent_id: string;
          agent_paused: boolean;
          clinic_account_created: boolean;
          clinic_account_created_at: string | null;
          clinic_account_created_at_source: string | null;
          contact_name: string | null;
          contact_number: string;
          created_at: string;
          device_id: string | null;
          followup_count: number;
          id: string;
          instance_name: string | null;
          is_waiting_reply: boolean;
          last_message_at: string | null;
          lead_data: Json;
          paused_by: Database["public"]["Enums"]["pause_origin"];
          status: Database["public"]["Enums"]["conversation_status"];
        };
        Insert: {
          agent_id: string;
          agent_paused?: boolean;
          clinic_account_created?: boolean;
          clinic_account_created_at?: string | null;
          clinic_account_created_at_source?: string | null;
          contact_name?: string | null;
          contact_number: string;
          created_at?: string;
          device_id?: string | null;
          followup_count?: number;
          id?: string;
          instance_name?: string | null;
          is_waiting_reply?: boolean;
          last_message_at?: string | null;
          lead_data?: Json;
          paused_by?: Database["public"]["Enums"]["pause_origin"];
          status?: Database["public"]["Enums"]["conversation_status"];
        };
        Update: {
          agent_id?: string;
          agent_paused?: boolean;
          clinic_account_created?: boolean;
          clinic_account_created_at?: string | null;
          clinic_account_created_at_source?: string | null;
          contact_name?: string | null;
          contact_number?: string;
          created_at?: string;
          device_id?: string | null;
          followup_count?: number;
          id?: string;
          instance_name?: string | null;
          is_waiting_reply?: boolean;
          last_message_at?: string | null;
          lead_data?: Json;
          paused_by?: Database["public"]["Enums"]["pause_origin"];
          status?: Database["public"]["Enums"]["conversation_status"];
        };
        Relationships: [
          {
            foreignKeyName: "conversations_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "conversations_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      crm_leads: {
        Row: {
          assigned_seller_id: string | null;
          claimed_at: string | null;
          claimed_from_queue_id: string | null;
          company_ref_id: string | null;
          contact_name: string;
          contact_number: string | null;
          conversation_id: string | null;
          created_at: string;
          empresa_id: string;
          erp_last_error: string | null;
          erp_sync_status: string;
          id: string;
          lead_queue_id: string | null;
          lifecycle_status: string;
          notes: string;
          pipeline_id: string;
          position: number;
          primary_email: string | null;
          routing_due_at: string | null;
          routing_source: string | null;
          routing_status: string;
          source_campaign_id: string | null;
          stage_id: string;
          updated_at: string;
          value: number | null;
        };
        Insert: {
          assigned_seller_id?: string | null;
          claimed_at?: string | null;
          claimed_from_queue_id?: string | null;
          company_ref_id?: string | null;
          contact_name: string;
          contact_number?: string | null;
          conversation_id?: string | null;
          created_at?: string;
          empresa_id?: string;
          erp_last_error?: string | null;
          erp_sync_status?: string;
          id?: string;
          lead_queue_id?: string | null;
          lifecycle_status?: string;
          notes?: string;
          pipeline_id: string;
          position?: number;
          primary_email?: string | null;
          routing_due_at?: string | null;
          routing_source?: string | null;
          routing_status?: string;
          source_campaign_id?: string | null;
          stage_id: string;
          updated_at?: string;
          value?: number | null;
        };
        Update: {
          assigned_seller_id?: string | null;
          claimed_at?: string | null;
          claimed_from_queue_id?: string | null;
          company_ref_id?: string | null;
          contact_name?: string;
          contact_number?: string | null;
          conversation_id?: string | null;
          created_at?: string;
          empresa_id?: string;
          erp_last_error?: string | null;
          erp_sync_status?: string;
          id?: string;
          lead_queue_id?: string | null;
          lifecycle_status?: string;
          notes?: string;
          pipeline_id?: string;
          position?: number;
          primary_email?: string | null;
          routing_due_at?: string | null;
          routing_source?: string | null;
          routing_status?: string;
          source_campaign_id?: string | null;
          stage_id?: string;
          updated_at?: string;
          value?: number | null;
        };
        Relationships: [
          {
            foreignKeyName: "crm_leads_assigned_pipeline_seller_fkey";
            columns: ["pipeline_id", "assigned_seller_id"];
            isOneToOne: false;
            referencedRelation: "pipeline_sellers";
            referencedColumns: ["pipeline_id", "seller_id"];
          },
          {
            foreignKeyName: "crm_leads_conversation_id_fkey";
            columns: ["conversation_id"];
            isOneToOne: true;
            referencedRelation: "conversations";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "crm_leads_pipeline_id_fkey";
            columns: ["pipeline_id"];
            isOneToOne: false;
            referencedRelation: "pipelines";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "crm_leads_pipeline_stage_fkey";
            columns: ["pipeline_id", "stage_id"];
            isOneToOne: false;
            referencedRelation: "pipeline_stages";
            referencedColumns: ["pipeline_id", "id"];
          },
        ];
      };
      crm_erp_integrations: {
        Row: {
          amount: number | null;
          company_name: string | null;
          contact_email: string | null;
          created_at: string;
          document: string | null;
          erp_customer_id: string | null;
          erp_opportunity_id: string | null;
          erp_subscription_id: string | null;
          last_action: string | null;
          last_error: string | null;
          last_synced_at: string | null;
          lead_id: string;
          product_code: string | null;
          product_name: string | null;
          payment_confirmed_at: string | null;
          payment_created_at: string | null;
          payment_id: string | null;
          payment_status: string | null;
          checkout_url: string | null;
          quantity: number;
          status: string;
          updated_at: string;
        };
        Insert: {
          amount?: number | null;
          company_name?: string | null;
          contact_email?: string | null;
          created_at?: string;
          document?: string | null;
          erp_customer_id?: string | null;
          erp_opportunity_id?: string | null;
          erp_subscription_id?: string | null;
          last_action?: string | null;
          last_error?: string | null;
          last_synced_at?: string | null;
          lead_id: string;
          product_code?: string | null;
          product_name?: string | null;
          payment_confirmed_at?: string | null;
          payment_created_at?: string | null;
          payment_id?: string | null;
          payment_status?: string | null;
          checkout_url?: string | null;
          quantity?: number;
          status?: string;
          updated_at?: string;
        };
        Update: {
          amount?: number | null;
          company_name?: string | null;
          contact_email?: string | null;
          created_at?: string;
          document?: string | null;
          erp_customer_id?: string | null;
          erp_opportunity_id?: string | null;
          erp_subscription_id?: string | null;
          last_action?: string | null;
          last_error?: string | null;
          last_synced_at?: string | null;
          lead_id?: string;
          product_code?: string | null;
          product_name?: string | null;
          payment_confirmed_at?: string | null;
          payment_created_at?: string | null;
          payment_id?: string | null;
          payment_status?: string | null;
          checkout_url?: string | null;
          quantity?: number;
          status?: string;
          updated_at?: string;
        };
        Relationships: [
          {
            foreignKeyName: "crm_erp_integrations_lead_id_fkey";
            columns: ["lead_id"];
            isOneToOne: true;
            referencedRelation: "crm_leads";
            referencedColumns: ["id"];
          },
        ];
      };
      erp_integration_outbox: {
        Row: {
          action: string;
          attempts: number;
          created_at: string;
          created_by: string;
          delivered_at: string | null;
          id: string;
          idempotency_key: string;
          last_error: string | null;
          lead_id: string;
          next_attempt_at: string;
          payload: Json;
          status: string;
          updated_at: string;
        };
        Insert: {
          action: string;
          attempts?: number;
          created_at?: string;
          created_by: string;
          delivered_at?: string | null;
          id?: string;
          idempotency_key: string;
          last_error?: string | null;
          lead_id: string;
          next_attempt_at?: string;
          payload?: Json;
          status?: string;
          updated_at?: string;
        };
        Update: {
          action?: string;
          attempts?: number;
          created_at?: string;
          created_by?: string;
          delivered_at?: string | null;
          id?: string;
          idempotency_key?: string;
          last_error?: string | null;
          lead_id?: string;
          next_attempt_at?: string;
          payload?: Json;
          status?: string;
          updated_at?: string;
        };
        Relationships: [
          {
            foreignKeyName: "erp_integration_outbox_lead_id_fkey";
            columns: ["lead_id"];
            isOneToOne: false;
            referencedRelation: "crm_leads";
            referencedColumns: ["id"];
          },
        ];
      };
      device_daily_usage: {
        Row: {
          day: string;
          device_id: string;
          sent_count: number;
        };
        Insert: {
          day?: string;
          device_id: string;
          sent_count?: number;
        };
        Update: {
          day?: string;
          device_id?: string;
          sent_count?: number;
        };
        Relationships: [
          {
            foreignKeyName: "device_daily_usage_device_id_fkey";
            columns: ["device_id"];
            isOneToOne: false;
            referencedRelation: "devices";
            referencedColumns: ["id"];
          },
        ];
      };
      devices: {
        Row: {
          admin_token: string | null;
          api_token: string | null;
          api_url: string | null;
          created_at: string;
          circuit_open_until: string | null;
          evolution_api_key: string | null;
          evolution_api_url: string | null;
          health_score: number;
          failure_streak: number;
          id: string;
          instance_name: string;
          instance_token: string | null;
          last_connected_at: string | null;
          last_error_code: string | null;
          last_health_check_at: string | null;
          name: string;
          pair_code: string | null;
          phone_number: string | null;
          provider: string;
          provider_state: string | null;
          qr_code: string | null;
          status: Database["public"]["Enums"]["device_status"];
          user_id: string;
        };
        Insert: {
          admin_token?: string | null;
          api_token?: string | null;
          api_url?: string | null;
          created_at?: string;
          circuit_open_until?: string | null;
          evolution_api_key?: string | null;
          evolution_api_url?: string | null;
          health_score?: number;
          failure_streak?: number;
          id?: string;
          instance_name: string;
          instance_token?: string | null;
          last_connected_at?: string | null;
          last_error_code?: string | null;
          last_health_check_at?: string | null;
          name: string;
          pair_code?: string | null;
          phone_number?: string | null;
          provider?: string;
          provider_state?: string | null;
          qr_code?: string | null;
          status?: Database["public"]["Enums"]["device_status"];
          user_id: string;
        };
        Update: {
          admin_token?: string | null;
          api_token?: string | null;
          api_url?: string | null;
          created_at?: string;
          circuit_open_until?: string | null;
          evolution_api_key?: string | null;
          evolution_api_url?: string | null;
          health_score?: number;
          failure_streak?: number;
          id?: string;
          instance_name?: string;
          instance_token?: string | null;
          last_connected_at?: string | null;
          last_error_code?: string | null;
          last_health_check_at?: string | null;
          name?: string;
          pair_code?: string | null;
          phone_number?: string | null;
          provider?: string;
          provider_state?: string | null;
          qr_code?: string | null;
          status?: Database["public"]["Enums"]["device_status"];
          user_id?: string;
        };
        Relationships: [];
      };
      lead_tasks: {
        Row: {
          created_at: string;
          created_by: string | null;
          done: boolean;
          done_at: string | null;
          done_by: string | null;
          due_date: string | null;
          icon: string;
          id: string;
          lead_id: string;
          position: number;
          template_id: string | null;
          title: string;
          updated_at: string;
        };
        Insert: {
          created_at?: string;
          created_by?: string | null;
          done?: boolean;
          done_at?: string | null;
          done_by?: string | null;
          due_date?: string | null;
          icon?: string;
          id?: string;
          lead_id: string;
          position?: number;
          template_id?: string | null;
          title: string;
          updated_at?: string;
        };
        Update: {
          created_at?: string;
          created_by?: string | null;
          done?: boolean;
          done_at?: string | null;
          done_by?: string | null;
          due_date?: string | null;
          icon?: string;
          id?: string;
          lead_id?: string;
          position?: number;
          template_id?: string | null;
          title?: string;
          updated_at?: string;
        };
        Relationships: [
          {
            foreignKeyName: "lead_tasks_lead_id_fkey";
            columns: ["lead_id"];
            isOneToOne: false;
            referencedRelation: "crm_leads";
            referencedColumns: ["id"];
          },
          {
            foreignKeyName: "lead_tasks_template_id_fkey";
            columns: ["template_id"];
            isOneToOne: false;
            referencedRelation: "activity_templates";
            referencedColumns: ["id"];
          },
        ];
      };
      messages: {
        Row: {
          content: string | null;
          conversation_id: string;
          created_at: string;
          evolution_message_id: string | null;
          id: string;
          media_type: Database["public"]["Enums"]["media_type"] | null;
          media_url: string | null;
          role: Database["public"]["Enums"]["message_role"];
        };
        Insert: {
          content?: string | null;
          conversation_id: string;
          created_at?: string;
          evolution_message_id?: string | null;
          id?: string;
          media_type?: Database["public"]["Enums"]["media_type"] | null;
          media_url?: string | null;
          role: Database["public"]["Enums"]["message_role"];
        };
        Update: {
          content?: string | null;
          conversation_id?: string;
          created_at?: string;
          evolution_message_id?: string | null;
          id?: string;
          media_type?: Database["public"]["Enums"]["media_type"] | null;
          media_url?: string | null;
          role?: Database["public"]["Enums"]["message_role"];
        };
        Relationships: [
          {
            foreignKeyName: "messages_conversation_id_fkey";
            columns: ["conversation_id"];
            isOneToOne: false;
            referencedRelation: "conversations";
            referencedColumns: ["id"];
          },
        ];
      };
      pipeline_rr_state: {
        Row: {
          last_index: number;
          pipeline_id: string;
        };
        Insert: {
          last_index?: number;
          pipeline_id: string;
        };
        Update: {
          last_index?: number;
          pipeline_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "pipeline_rr_state_pipeline_id_fkey";
            columns: ["pipeline_id"];
            isOneToOne: true;
            referencedRelation: "pipelines";
            referencedColumns: ["id"];
          },
        ];
      };
      pipeline_sellers: {
        Row: {
          pipeline_id: string;
          position: number;
          seller_id: string;
        };
        Insert: {
          pipeline_id: string;
          position?: number;
          seller_id: string;
        };
        Update: {
          pipeline_id?: string;
          position?: number;
          seller_id?: string;
        };
        Relationships: [
          {
            foreignKeyName: "pipeline_sellers_pipeline_id_fkey";
            columns: ["pipeline_id"];
            isOneToOne: false;
            referencedRelation: "pipelines";
            referencedColumns: ["id"];
          },
        ];
      };
      pipeline_stages: {
        Row: {
          color: string;
          id: string;
          name: string;
          pipeline_id: string;
          position: number;
        };
        Insert: {
          color?: string;
          id?: string;
          name: string;
          pipeline_id: string;
          position?: number;
        };
        Update: {
          color?: string;
          id?: string;
          name?: string;
          pipeline_id?: string;
          position?: number;
        };
        Relationships: [
          {
            foreignKeyName: "pipeline_stages_pipeline_id_fkey";
            columns: ["pipeline_id"];
            isOneToOne: false;
            referencedRelation: "pipelines";
            referencedColumns: ["id"];
          },
        ];
      };
      pipelines: {
        Row: {
          created_at: string;
          id: string;
          name: string;
          owner_id: string;
          position: number;
        };
        Insert: {
          created_at?: string;
          id?: string;
          name: string;
          owner_id: string;
          position?: number;
        };
        Update: {
          created_at?: string;
          id?: string;
          name?: string;
          owner_id?: string;
          position?: number;
        };
        Relationships: [];
      };
      profiles: {
        Row: {
          active: boolean;
          avatar_url: string | null;
          created_at: string;
          email: string | null;
          id: string;
          name: string | null;
          plan: Database["public"]["Enums"]["plan_type"];
          updated_at: string;
        };
        Insert: {
          active?: boolean;
          avatar_url?: string | null;
          created_at?: string;
          email?: string | null;
          id: string;
          name?: string | null;
          plan?: Database["public"]["Enums"]["plan_type"];
          updated_at?: string;
        };
        Update: {
          active?: boolean;
          avatar_url?: string | null;
          created_at?: string;
          email?: string | null;
          id?: string;
          name?: string | null;
          plan?: Database["public"]["Enums"]["plan_type"];
          updated_at?: string;
        };
        Relationships: [];
      };
      simulator_shares: {
        Row: {
          agent_id: string;
          created_at: string;
          expires_at: string;
          id: string;
          token: string;
        };
        Insert: {
          agent_id: string;
          created_at?: string;
          expires_at?: string;
          id?: string;
          token?: string;
        };
        Update: {
          agent_id?: string;
          created_at?: string;
          expires_at?: string;
          id?: string;
          token?: string;
        };
        Relationships: [
          {
            foreignKeyName: "simulator_shares_agent_id_fkey";
            columns: ["agent_id"];
            isOneToOne: false;
            referencedRelation: "agents";
            referencedColumns: ["id"];
          },
        ];
      };
      user_roles: {
        Row: {
          id: string;
          role: Database["public"]["Enums"]["app_role"];
          user_id: string;
        };
        Insert: {
          id?: string;
          role: Database["public"]["Enums"]["app_role"];
          user_id: string;
        };
        Update: {
          id?: string;
          role?: Database["public"]["Enums"]["app_role"];
          user_id?: string;
        };
        Relationships: [];
      };
    };
    Views: {
      [_ in never]: never;
    };
    Functions: {
      acquire_job_lease: {
        Args: { p_job_name: string; p_lease_seconds: number };
        Returns: string;
      };
      claim_agent_message_jobs: {
        Args: { p_limit: number; p_worker_id: string };
        Returns: Database["public"]["Tables"]["agent_message_jobs"]["Row"][];
      };
      claim_blast_contacts: {
        Args: { p_campaign_id: string; p_limit: number; p_worker_id: string };
        Returns: Database["public"]["Tables"]["blast_contacts"]["Row"][];
      };
      create_crm_lead_for_transfer: {
        Args: { _conversation_id: string };
        Returns: {
          assigned_seller_id: string | null;
          contact_name: string;
          contact_number: string;
          conversation_id: string | null;
          created_at: string;
          id: string;
          notes: string;
          pipeline_id: string;
          position: number;
          stage_id: string;
          updated_at: string;
          value: number | null;
        };
        SetofOptions: {
          from: "*";
          to: "crm_leads";
          isOneToOne: true;
          isSetofReturn: false;
        };
      };
      ensure_lead_tasks: { Args: { _lead_id: string }; Returns: undefined };
      find_blast_agent_for_reply: {
        Args: { _device_id: string; _phone: string };
        Returns: string;
      };
      find_webhook_device_for_service: {
        Args: { p_instance_value: string; p_provider: string };
        Returns: string;
      };
      increment_device_usage: {
        Args: { p_device_id: string };
        Returns: undefined;
      };
      enqueue_agent_message_job: {
        Args: {
          p_agent_id: string;
          p_conversation_id: string;
          p_device_id: string;
          p_incoming_message_id: string;
        };
        Returns: string;
      };
      control_blast_campaign: {
        Args: { p_action: string; p_campaign_id: string };
        Returns: Database["public"]["Tables"]["blast_campaigns"]["Row"];
      };
      eva_conversation_human_send_allowed: {
        Args: { p_conversation_id: string };
        Returns: boolean;
      };
      eva_conversation_return_to_ai: {
        Args: {
          p_conversation_id: string;
          p_customer_expectation: string;
          p_idempotency_key: string;
          p_next_action: string;
          p_outcome_code: string;
          p_summary: string;
        };
        Returns: Json;
      };
      eva_conversation_takeover: {
        Args: {
          p_conversation_id: string;
          p_idempotency_key: string;
          p_note: string;
          p_reason_code: string;
        };
        Returns: Json;
      };
      get_device_credentials_for_service: {
        Args: { p_device_id: string };
        Returns: {
          admin_token: string | null;
          api_token: string | null;
          api_url: string | null;
          instance_token: string | null;
        }[];
      };
      get_operational_report: {
        Args: { p_empresa_id: string; p_filters?: Json };
        Returns: Json;
      };
      record_device_health: {
        Args: {
          p_circuit_seconds?: number;
          p_device_id: string;
          p_error_code: string | null;
          p_healthy: boolean;
          p_provider_state: string;
        };
        Returns: Database["public"]["Tables"]["devices"]["Row"];
      };
      resolve_blast_contact: {
        Args: { p_contact_id: string; p_resolution: string };
        Returns: Database["public"]["Tables"]["blast_contacts"]["Row"];
      };
      resolve_inbound_route: {
        Args: { p_device_id: string; p_phone: string };
        Returns: {
          agent_id: string | null;
          conversation_id: string | null;
          route_reason: string;
          routing_conflict: boolean;
        }[];
      };
      save_agent_device_pool: {
        Args: { p_agent_id: string; p_devices: Json };
        Returns: undefined;
      };
      retry_agent_message_job: {
        Args: { p_job_id: string };
        Returns: undefined;
      };
      set_receptive_agent_reply_state: {
        Args: { p_agent_id: string; p_paused: boolean };
        Returns: undefined;
      };
      start_blast_campaign: {
        Args: { p_campaign_id: string };
        Returns: Database["public"]["Tables"]["blast_campaigns"]["Row"];
      };
      upsert_device_credentials_for_service: {
        Args: {
          p_admin_token: string | null;
          p_api_token: string | null;
          p_api_url: string | null;
          p_device_id: string;
          p_instance_token: string | null;
        };
        Returns: undefined;
      };
    };
    Enums: {
      agent_status: "active" | "paused" | "inactive";
      agent_type: "receptive" | "prospecting";
      app_role:
        | "admin"
        | "moderator"
        | "user"
        | "client"
        | "seller"
        | "supervisor"
        | "c_level"
        | "sales_manager"
        | "franchise_manager";
      appointment_status: "scheduled" | "confirmed" | "cancelled" | "completed";
      campaign_status: "pending" | "running" | "paused" | "completed" | "error";
      contact_status:
        | "pending"
        | "sent"
        | "error"
        | "replied"
        | "processing"
        | "delivery_unknown"
        | "cancelled";
      conversation_status: "active" | "paused" | "transferred" | "closed";
      device_status: "disconnected" | "connecting" | "connected" | "error";
      llm_provider: "claude" | "openai" | "deepseek";
      media_type: "image" | "audio" | "document" | "video";
      message_role: "user" | "assistant" | "system";
      pause_origin: "none" | "ai" | "human";
      plan_type: "free" | "pro" | "enterprise";
      reminder_status: "pending" | "sent" | "confirmed" | "skipped";
      tone_type: "formal" | "semi-formal" | "casual";
    };
    CompositeTypes: {
      [_ in never]: never;
    };
  };
};

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">;

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">];

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals;
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals;
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R;
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] & DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R;
      }
      ? R
      : never
    : never;

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals;
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals;
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I;
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I;
      }
      ? I
      : never
    : never;

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals;
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals;
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U;
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U;
      }
      ? U
      : never
    : never;

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals;
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals;
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never;

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals;
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals;
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never;

export const Constants = {
  public: {
    Enums: {
      agent_status: ["active", "paused", "inactive"],
      agent_type: ["receptive", "prospecting"],
      app_role: [
        "admin",
        "moderator",
        "user",
        "client",
        "seller",
        "supervisor",
        "c_level",
        "sales_manager",
        "franchise_manager",
      ],
      appointment_status: ["scheduled", "confirmed", "cancelled", "completed"],
      campaign_status: ["pending", "running", "paused", "completed", "error"],
      contact_status: [
        "pending",
        "sent",
        "error",
        "replied",
        "processing",
        "delivery_unknown",
        "cancelled",
      ],
      conversation_status: ["active", "paused", "transferred", "closed"],
      device_status: ["disconnected", "connecting", "connected", "error"],
      llm_provider: ["claude", "openai", "deepseek"],
      media_type: ["image", "audio", "document", "video"],
      message_role: ["user", "assistant", "system"],
      pause_origin: ["none", "ai", "human"],
      plan_type: ["free", "pro", "enterprise"],
      reminder_status: ["pending", "sent", "confirmed", "skipped"],
      tone_type: ["formal", "semi-formal", "casual"],
    },
  },
} as const;
