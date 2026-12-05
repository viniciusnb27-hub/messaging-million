CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TABLE IF NOT EXISTS public.profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  central_user_id TEXT UNIQUE,
  name TEXT NOT NULL,
  email TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'seller' CHECK (role IN ('seller', 'manager', 'admin', 'root_admin')),
  central_status TEXT NOT NULL DEFAULT 'active',
  avatar_url TEXT,
  last_synced_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.sellers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id UUID NOT NULL UNIQUE REFERENCES public.profiles(id) ON DELETE CASCADE,
  score_total NUMERIC NOT NULL DEFAULT 0,
  current_level INTEGER NOT NULL DEFAULT 0,
  compliance_status TEXT NOT NULL DEFAULT 'safe' CHECK (compliance_status IN ('safe', 'attention', 'failed')),
  daily_lead_limit INTEGER NOT NULL DEFAULT 0,
  leads_assigned_today INTEGER NOT NULL DEFAULT 0,
  conversion_rate NUMERIC NOT NULL DEFAULT 0,
  response_rate NUMERIC NOT NULL DEFAULT 0,
  simulations_passed INTEGER NOT NULL DEFAULT 0,
  spin_simulation_passed BOOLEAN NOT NULL DEFAULT false,
  objection_simulation_passed BOOLEAN NOT NULL DEFAULT false,
  crm_completion_rate NUMERIC NOT NULL DEFAULT 0,
  compliance_violations INTEGER NOT NULL DEFAULT 0,
  recurring_errors JSONB NOT NULL DEFAULT '[]'::jsonb,
  certified_at TIMESTAMPTZ,
  blocked_until TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.training_modules (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  external_id TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  slug TEXT NOT NULL UNIQUE,
  description TEXT NOT NULL,
  objective TEXT NOT NULL DEFAULT '',
  "order" INTEGER NOT NULL,
  is_eliminatory BOOLEAN NOT NULL DEFAULT false,
  required_score INTEGER NOT NULL DEFAULT 80,
  cover_type TEXT NOT NULL,
  cards_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  exercise TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.lessons (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  external_id TEXT NOT NULL,
  module_id UUID NOT NULL REFERENCES public.training_modules(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  content TEXT NOT NULL,
  video_embed_url TEXT,
  "order" INTEGER NOT NULL,
  duration_minutes INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (module_id, external_id)
);

CREATE TABLE IF NOT EXISTS public.seller_module_progress (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  module_id UUID NOT NULL REFERENCES public.training_modules(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'locked' CHECK (status IN ('locked', 'in_progress', 'completed', 'failed')),
  progress INTEGER NOT NULL DEFAULT 0,
  score INTEGER NOT NULL DEFAULT 0,
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (seller_id, module_id)
);

CREATE TABLE IF NOT EXISTS public.product_prices (
  id TEXT PRIMARY KEY,
  category TEXT NOT NULL,
  name TEXT NOT NULL,
  price NUMERIC NOT NULL,
  price_label TEXT NOT NULL,
  notes TEXT,
  min_lives INTEGER,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.quizzes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  module_id UUID REFERENCES public.training_modules(id) ON DELETE SET NULL,
  external_id TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'diagnostic',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.quiz_questions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  quiz_id UUID NOT NULL REFERENCES public.quizzes(id) ON DELETE CASCADE,
  external_id TEXT NOT NULL,
  question TEXT NOT NULL,
  options_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  correct_answer TEXT NOT NULL,
  explanation TEXT NOT NULL,
  category TEXT NOT NULL,
  weight INTEGER NOT NULL DEFAULT 1,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (quiz_id, external_id)
);

CREATE TABLE IF NOT EXISTS public.quiz_attempts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  quiz_id UUID NOT NULL REFERENCES public.quizzes(id) ON DELETE CASCADE,
  score INTEGER NOT NULL,
  answers_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  passed BOOLEAN NOT NULL DEFAULT false,
  compliance_failed BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.simulations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  external_id TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  persona TEXT NOT NULL,
  context TEXT NOT NULL,
  pain TEXT NOT NULL,
  objections_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  transactional_state TEXT NOT NULL,
  difficulty TEXT NOT NULL,
  target_skills_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  opening_message TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.simulation_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  simulation_id UUID NOT NULL REFERENCES public.simulations(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'started',
  transcript_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS public.simulation_evaluations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id UUID REFERENCES public.simulation_sessions(id) ON DELETE SET NULL,
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  score_total INTEGER NOT NULL,
  scores_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  approved BOOLEAN NOT NULL DEFAULT false,
  level_detected TEXT NOT NULL,
  strengths_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  improvements_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  compliance_violations_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  next_action TEXT NOT NULL,
  raw_ai_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.leads (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  external_id TEXT UNIQUE,
  name TEXT NOT NULL,
  company TEXT,
  type TEXT NOT NULL,
  lives_count INTEGER NOT NULL DEFAULT 0,
  pain TEXT NOT NULL,
  source TEXT NOT NULL,
  product_interest TEXT NOT NULL,
  lead_score INTEGER NOT NULL DEFAULT 0,
  urgency TEXT NOT NULL DEFAULT 'Media',
  is_decision_maker BOOLEAN NOT NULL DEFAULT false,
  status TEXT NOT NULL DEFAULT 'novo',
  assigned_to UUID REFERENCES public.sellers(id) ON DELETE SET NULL,
  assigned_at TIMESTAMPTZ,
  next_step TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.crm_records (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  lead_id UUID NOT NULL REFERENCES public.leads(id) ON DELETE CASCADE,
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  lead_type TEXT NOT NULL,
  lives_count INTEGER NOT NULL,
  main_pain TEXT NOT NULL,
  indicated_product TEXT NOT NULL,
  main_objection TEXT NOT NULL,
  presented_price TEXT NOT NULL,
  next_step TEXT NOT NULL,
  follow_up_date DATE NOT NULL,
  conversation_summary TEXT NOT NULL,
  completed BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.compliance_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL,
  source_id UUID,
  risk_phrase TEXT NOT NULL,
  severity TEXT NOT NULL,
  suggested_response TEXT NOT NULL,
  resolved BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.conversation_reviews (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  lead_id UUID REFERENCES public.leads(id) ON DELETE SET NULL,
  conversation_text TEXT NOT NULL,
  score_total INTEGER NOT NULL,
  analysis_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.lead_access_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  previous_level INTEGER NOT NULL,
  new_level INTEGER NOT NULL,
  reason TEXT NOT NULL,
  daily_limit INTEGER,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.seller_score_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  source_type TEXT NOT NULL,
  source_id UUID,
  delta INTEGER NOT NULL DEFAULT 0,
  score_after INTEGER NOT NULL,
  reason TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.seller_training_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active',
  items_json JSONB NOT NULL DEFAULT '[]'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.academy_settings (
  key TEXT PRIMARY KEY,
  value_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.admin_audit_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_central_user_id TEXT NOT NULL,
  target_seller_id UUID REFERENCES public.sellers(id) ON DELETE SET NULL,
  action TEXT NOT NULL,
  reason TEXT NOT NULL,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_profiles_central_user_id ON public.profiles(central_user_id);
CREATE INDEX IF NOT EXISTS idx_sellers_profile_id ON public.sellers(profile_id);
CREATE INDEX IF NOT EXISTS idx_progress_seller_module ON public.seller_module_progress(seller_id, module_id);
CREATE INDEX IF NOT EXISTS idx_lessons_module_order ON public.lessons(module_id, "order");
CREATE INDEX IF NOT EXISTS idx_quiz_attempts_seller_id ON public.quiz_attempts(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_simulation_sessions_seller_id ON public.simulation_sessions(seller_id, started_at);
CREATE INDEX IF NOT EXISTS idx_simulation_evaluations_seller_id ON public.simulation_evaluations(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_leads_assigned_status ON public.leads(assigned_to, status);
CREATE INDEX IF NOT EXISTS idx_crm_records_seller_id ON public.crm_records(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_compliance_events_seller_created ON public.compliance_events(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_conversation_reviews_seller_id ON public.conversation_reviews(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_lead_access_logs_seller_id ON public.lead_access_logs(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_score_events_seller_created ON public.seller_score_events(seller_id, created_at);
CREATE INDEX IF NOT EXISTS idx_admin_audit_target_created ON public.admin_audit_logs(target_seller_id, created_at);

DROP TRIGGER IF EXISTS set_profiles_updated_at ON public.profiles;
CREATE TRIGGER set_profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_sellers_updated_at ON public.sellers;
CREATE TRIGGER set_sellers_updated_at BEFORE UPDATE ON public.sellers FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_training_modules_updated_at ON public.training_modules;
CREATE TRIGGER set_training_modules_updated_at BEFORE UPDATE ON public.training_modules FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_lessons_updated_at ON public.lessons;
CREATE TRIGGER set_lessons_updated_at BEFORE UPDATE ON public.lessons FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_seller_module_progress_updated_at ON public.seller_module_progress;
CREATE TRIGGER set_seller_module_progress_updated_at BEFORE UPDATE ON public.seller_module_progress FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_product_prices_updated_at ON public.product_prices;
CREATE TRIGGER set_product_prices_updated_at BEFORE UPDATE ON public.product_prices FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_quizzes_updated_at ON public.quizzes;
CREATE TRIGGER set_quizzes_updated_at BEFORE UPDATE ON public.quizzes FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_quiz_questions_updated_at ON public.quiz_questions;
CREATE TRIGGER set_quiz_questions_updated_at BEFORE UPDATE ON public.quiz_questions FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_simulations_updated_at ON public.simulations;
CREATE TRIGGER set_simulations_updated_at BEFORE UPDATE ON public.simulations FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_leads_updated_at ON public.leads;
CREATE TRIGGER set_leads_updated_at BEFORE UPDATE ON public.leads FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_crm_records_updated_at ON public.crm_records;
CREATE TRIGGER set_crm_records_updated_at BEFORE UPDATE ON public.crm_records FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
DROP TRIGGER IF EXISTS set_training_plans_updated_at ON public.seller_training_plans;
CREATE TRIGGER set_training_plans_updated_at BEFORE UPDATE ON public.seller_training_plans FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
