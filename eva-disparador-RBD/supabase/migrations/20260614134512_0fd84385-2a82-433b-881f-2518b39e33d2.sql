CREATE TYPE public.app_role AS ENUM ('admin', 'moderator', 'user', 'client');
CREATE TYPE public.agent_type AS ENUM ('receptive', 'prospecting');
CREATE TYPE public.agent_status AS ENUM ('active', 'paused', 'inactive');
CREATE TYPE public.tone_type AS ENUM ('formal', 'semi-formal', 'casual');
CREATE TYPE public.llm_provider AS ENUM ('claude', 'openai', 'deepseek');
CREATE TYPE public.conversation_status AS ENUM ('active', 'paused', 'transferred', 'closed');
CREATE TYPE public.message_role AS ENUM ('user', 'assistant', 'system');
CREATE TYPE public.media_type AS ENUM ('image', 'audio', 'document', 'video');
CREATE TYPE public.campaign_status AS ENUM ('pending', 'running', 'paused', 'completed', 'error');
CREATE TYPE public.contact_status AS ENUM ('pending', 'sent', 'error', 'replied');
CREATE TYPE public.plan_type AS ENUM ('free', 'pro', 'enterprise');
CREATE TYPE public.device_status AS ENUM ('disconnected', 'connecting', 'connected', 'error');
CREATE TYPE public.appointment_status AS ENUM ('scheduled', 'confirmed', 'cancelled', 'completed');
CREATE TYPE public.reminder_status AS ENUM ('pending', 'sent', 'confirmed', 'skipped');
CREATE TYPE public.pause_origin AS ENUM ('none', 'ai', 'human');

CREATE OR REPLACE FUNCTION public.update_updated_at_column() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$ BEGIN NEW.updated_at = now(); RETURN NEW; END; $$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  name text,
  email text,
  avatar_url text,
  plan public.plan_type NOT NULL DEFAULT 'free',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE ON public.profiles TO authenticated;
GRANT ALL ON public.profiles TO service_role;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can view own profile" ON public.profiles FOR SELECT TO authenticated USING (auth.uid() = id);
CREATE POLICY "Users can update own profile" ON public.profiles FOR UPDATE TO authenticated USING (auth.uid() = id) WITH CHECK (auth.uid() = id);
CREATE POLICY "Users can insert own profile" ON public.profiles FOR INSERT TO authenticated WITH CHECK (auth.uid() = id);
CREATE TRIGGER update_profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

CREATE TABLE public.user_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  role public.app_role NOT NULL,
  UNIQUE (user_id, role)
);
GRANT SELECT ON public.user_roles TO authenticated;
GRANT ALL ON public.user_roles TO service_role;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can view own roles" ON public.user_roles FOR SELECT TO authenticated USING (auth.uid() = user_id);

CREATE OR REPLACE FUNCTION public.has_role(_user_id uuid, _role public.app_role) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$ SELECT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _user_id AND role = _role) $$;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) TO authenticated, service_role;

CREATE TABLE public.devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  name text NOT NULL,
  evolution_api_url text NOT NULL,
  evolution_api_key text NOT NULL,
  instance_name text NOT NULL,
  phone_number text,
  status public.device_status NOT NULL DEFAULT 'disconnected',
  qr_code text,
  last_connected_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.devices TO authenticated;
GRANT ALL ON public.devices TO service_role;
ALTER TABLE public.devices ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.client_device_access (
  user_id uuid NOT NULL,
  device_id uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, device_id)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.client_device_access TO authenticated;
GRANT ALL ON public.client_device_access TO service_role;
ALTER TABLE public.client_device_access ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can view own access" ON public.client_device_access FOR SELECT TO authenticated USING (auth.uid() = user_id OR public.has_role(auth.uid(), 'admin'));
CREATE POLICY "Admins manage access" ON public.client_device_access FOR ALL TO authenticated USING (public.has_role(auth.uid(), 'admin')) WITH CHECK (public.has_role(auth.uid(), 'admin'));

CREATE OR REPLACE FUNCTION public.user_can_access_device(_user uuid, _device uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$ SELECT EXISTS (SELECT 1 FROM public.devices WHERE id = _device AND user_id = _user) OR EXISTS (SELECT 1 FROM public.client_device_access WHERE user_id = _user AND device_id = _device) $$;
GRANT EXECUTE ON FUNCTION public.user_can_access_device(uuid, uuid) TO authenticated, service_role;
CREATE POLICY "Users select own or granted devices" ON public.devices FOR SELECT TO authenticated USING (auth.uid() = user_id OR public.user_can_access_device(auth.uid(), id));
CREATE POLICY "Users insert own devices" ON public.devices FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users update own devices" ON public.devices FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users delete own devices" ON public.devices FOR DELETE TO authenticated USING (auth.uid() = user_id);

CREATE TABLE public.agents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  name text NOT NULL,
  type public.agent_type NOT NULL DEFAULT 'receptive',
  status public.agent_status NOT NULL DEFAULT 'inactive',
  device_id uuid REFERENCES public.devices(id) ON DELETE SET NULL,
  transfer_number text,
  transfer_trigger text,
  llm_provider public.llm_provider NOT NULL DEFAULT 'claude',
  llm_model text DEFAULT 'claude-sonnet-4-20250514',
  llm_api_key text,
  prompt_compiled text,
  custom_prompt_enabled boolean NOT NULL DEFAULT false,
  followup_start_message integer DEFAULT 3,
  followup_max integer DEFAULT 3,
  followup_interval_minutes integer DEFAULT 120,
  restrictions text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.agents TO authenticated;
GRANT ALL ON public.agents TO service_role;
ALTER TABLE public.agents ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own agents" ON public.agents FOR ALL TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Clients can view agents of granted devices" ON public.agents FOR SELECT TO authenticated USING (device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), device_id));
CREATE TRIGGER update_agents_updated_at BEFORE UPDATE ON public.agents FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

CREATE TABLE public.agent_config (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  agent_persona_name text,
  company_name text,
  segment text,
  tone public.tone_type NOT NULL DEFAULT 'semi-formal',
  product_service_description text,
  welcome_message text,
  first_prospecting_message text,
  prospecting_messages jsonb,
  qualification_questions jsonb DEFAULT '[]'::jsonb,
  objection_handlers jsonb DEFAULT '[]'::jsonb,
  ai_restrictions text,
  transfer_summary_template text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.agent_config TO authenticated;
GRANT ALL ON public.agent_config TO service_role;
ALTER TABLE public.agent_config ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own agent configs" ON public.agent_config FOR ALL TO authenticated USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = agent_config.agent_id AND agents.user_id = auth.uid())) WITH CHECK (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = agent_config.agent_id AND agents.user_id = auth.uid()));
CREATE TRIGGER update_agent_config_updated_at BEFORE UPDATE ON public.agent_config FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

CREATE TABLE public.agent_integrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  provider text NOT NULL,
  enabled boolean NOT NULL DEFAULT true,
  config jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (agent_id, provider)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.agent_integrations TO authenticated;
GRANT ALL ON public.agent_integrations TO service_role;
ALTER TABLE public.agent_integrations ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own agent integrations" ON public.agent_integrations FOR ALL TO authenticated USING (EXISTS (SELECT 1 FROM public.agents a WHERE a.id = agent_integrations.agent_id AND a.user_id = auth.uid())) WITH CHECK (EXISTS (SELECT 1 FROM public.agents a WHERE a.id = agent_integrations.agent_id AND a.user_id = auth.uid()));
CREATE INDEX idx_agent_integrations_agent ON public.agent_integrations(agent_id);
CREATE TRIGGER update_agent_integrations_updated_at BEFORE UPDATE ON public.agent_integrations FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

CREATE TABLE public.conversations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  device_id uuid REFERENCES public.devices(id) ON DELETE SET NULL,
  instance_name text,
  contact_number text NOT NULL,
  contact_name text,
  status public.conversation_status NOT NULL DEFAULT 'active',
  agent_paused boolean NOT NULL DEFAULT false,
  paused_by public.pause_origin NOT NULL DEFAULT 'none',
  is_waiting_reply boolean NOT NULL DEFAULT false,
  followup_count integer NOT NULL DEFAULT 0,
  last_message_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (agent_id, device_id, contact_number)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.conversations TO authenticated;
GRANT ALL ON public.conversations TO service_role;
ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users select conversations" ON public.conversations FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()) OR (device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), device_id)));
CREATE POLICY "Users insert conversations" ON public.conversations FOR INSERT TO authenticated WITH CHECK (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()));
CREATE POLICY "Users update conversations" ON public.conversations FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()) OR (device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), device_id))) WITH CHECK (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()) OR (device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), device_id)));
CREATE POLICY "Users delete conversations" ON public.conversations FOR DELETE TO authenticated USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()));
CREATE INDEX conversations_agent_device_contact_active ON public.conversations(agent_id, device_id, contact_number) WHERE status IN ('active', 'paused', 'transferred');

CREATE TABLE public.messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  role public.message_role NOT NULL,
  content text,
  media_url text,
  media_type public.media_type,
  evolution_message_id text,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.messages TO authenticated;
GRANT ALL ON public.messages TO service_role;
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users select messages" ON public.messages FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid()) OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), c.device_id)));
CREATE POLICY "Users insert messages" ON public.messages FOR INSERT TO authenticated WITH CHECK (EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid()) OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), c.device_id)));
CREATE POLICY "Users update messages" ON public.messages FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid()));
CREATE POLICY "Users delete messages" ON public.messages FOR DELETE TO authenticated USING (EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid()));
CREATE UNIQUE INDEX idx_messages_evolution_id ON public.messages(evolution_message_id) WHERE evolution_message_id IS NOT NULL;

CREATE TABLE public.blast_campaigns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  name text NOT NULL,
  status public.campaign_status NOT NULL DEFAULT 'pending',
  total_contacts integer NOT NULL DEFAULT 0,
  sent_count integer NOT NULL DEFAULT 0,
  error_count integer NOT NULL DEFAULT 0,
  batch_size integer NOT NULL DEFAULT 10,
  interval_seconds integer NOT NULL DEFAULT 45,
  scheduled_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  started_at timestamptz,
  completed_at timestamptz
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.blast_campaigns TO authenticated;
GRANT ALL ON public.blast_campaigns TO service_role;
ALTER TABLE public.blast_campaigns ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own campaigns" ON public.blast_campaigns FOR ALL TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE TABLE public.blast_contacts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id uuid NOT NULL REFERENCES public.blast_campaigns(id) ON DELETE CASCADE,
  phone text NOT NULL,
  name text,
  custom_vars jsonb,
  metadata jsonb,
  status public.contact_status NOT NULL DEFAULT 'pending',
  error_message text,
  sent_at timestamptz
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.blast_contacts TO authenticated;
GRANT ALL ON public.blast_contacts TO service_role;
ALTER TABLE public.blast_contacts ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own blast contacts" ON public.blast_contacts FOR ALL TO authenticated USING (EXISTS (SELECT 1 FROM public.blast_campaigns WHERE blast_campaigns.id = blast_contacts.campaign_id AND blast_campaigns.user_id = auth.uid())) WITH CHECK (EXISTS (SELECT 1 FROM public.blast_campaigns WHERE blast_campaigns.id = blast_contacts.campaign_id AND blast_campaigns.user_id = auth.uid()));

CREATE TABLE public.simulator_shares (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  token uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE,
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '7 days'),
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.simulator_shares TO authenticated;
GRANT SELECT ON public.simulator_shares TO anon;
GRANT ALL ON public.simulator_shares TO service_role;
ALTER TABLE public.simulator_shares ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own simulator shares" ON public.simulator_shares FOR ALL TO authenticated USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = simulator_shares.agent_id AND agents.user_id = auth.uid())) WITH CHECK (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = simulator_shares.agent_id AND agents.user_id = auth.uid()));
CREATE POLICY "Anyone can read valid shares" ON public.simulator_shares FOR SELECT TO anon, authenticated USING (expires_at > now());

CREATE TABLE public.chip_warmups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  provider text NOT NULL,
  api_url text NOT NULL,
  instance_name text,
  token text,
  status text NOT NULL DEFAULT 'connected',
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.chip_warmups TO authenticated;
GRANT ALL ON public.chip_warmups TO service_role;
ALTER TABLE public.chip_warmups ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users can manage own chip warmups" ON public.chip_warmups FOR ALL TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE TABLE public.blacklist (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  device_id uuid REFERENCES public.devices(id) ON DELETE CASCADE,
  phone text NOT NULL,
  label text,
  created_at timestamptz DEFAULT now(),
  UNIQUE (user_id, device_id, phone)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.blacklist TO authenticated;
GRANT ALL ON public.blacklist TO service_role;
ALTER TABLE public.blacklist ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users manage own blacklist" ON public.blacklist FOR ALL TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE TABLE public.appointments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  agent_id uuid NOT NULL REFERENCES public.agents(id) ON DELETE CASCADE,
  conversation_id uuid REFERENCES public.conversations(id) ON DELETE SET NULL,
  device_id uuid REFERENCES public.devices(id) ON DELETE SET NULL,
  contact_number text NOT NULL,
  contact_name text,
  start_time timestamptz NOT NULL,
  end_time timestamptz,
  clinic_name text,
  specialty_name text,
  external_id text,
  status public.appointment_status NOT NULL DEFAULT 'scheduled',
  reminder_24h_status public.reminder_status NOT NULL DEFAULT 'pending',
  reminder_24h_sent_at timestamptz,
  reminder_2h_status public.reminder_status NOT NULL DEFAULT 'pending',
  reminder_2h_sent_at timestamptz,
  confirmed_at timestamptz,
  confirmed_via text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.appointments TO authenticated;
GRANT ALL ON public.appointments TO service_role;
ALTER TABLE public.appointments ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users select appointments" ON public.appointments FOR SELECT TO authenticated USING (auth.uid() = user_id OR (device_id IS NOT NULL AND public.user_can_access_device(auth.uid(), device_id)));
CREATE POLICY "Users insert appointments" ON public.appointments FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users update appointments" ON public.appointments FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users delete appointments" ON public.appointments FOR DELETE TO authenticated USING (auth.uid() = user_id);
CREATE INDEX idx_appointments_start_time ON public.appointments(start_time) WHERE status = 'scheduled';
CREATE INDEX idx_appointments_conversation ON public.appointments(conversation_id);
CREATE INDEX idx_appointments_user ON public.appointments(user_id);
CREATE TRIGGER update_appointments_updated_at BEFORE UPDATE ON public.appointments FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
ALTER PUBLICATION supabase_realtime ADD TABLE public.blast_campaigns;
ALTER PUBLICATION supabase_realtime ADD TABLE public.blast_contacts;