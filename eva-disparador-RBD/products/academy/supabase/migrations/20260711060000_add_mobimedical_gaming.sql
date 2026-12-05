CREATE TABLE IF NOT EXISTS public.game_missions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  external_id TEXT NOT NULL UNIQUE,
  company_id TEXT NOT NULL DEFAULT 'mobimedical',
  title TEXT NOT NULL,
  district TEXT NOT NULL,
  description TEXT NOT NULL,
  version INTEGER NOT NULL DEFAULT 1 CHECK (version > 0),
  status TEXT NOT NULL DEFAULT 'published' CHECK (status IN ('draft', 'published', 'archived')),
  definition_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.game_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  mission_id UUID NOT NULL REFERENCES public.game_missions(id) ON DELETE RESTRICT,
  mode TEXT NOT NULL DEFAULT 'campaign' CHECK (mode IN ('campaign', 'duty', 'arena', 'laboratory', 'league')),
  status TEXT NOT NULL DEFAULT 'in_progress' CHECK (status IN ('in_progress', 'completed', 'abandoned')),
  checkpoint_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  score_total INTEGER CHECK (score_total BETWEEN 0 AND 100),
  started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.game_session_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id UUID NOT NULL REFERENCES public.game_sessions(id) ON DELETE CASCADE,
  action_type TEXT NOT NULL,
  idempotency_key TEXT NOT NULL,
  payload_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  result_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (session_id, idempotency_key)
);

CREATE TABLE IF NOT EXISTS public.seller_game_mission_progress (
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  mission_id UUID NOT NULL REFERENCES public.game_missions(id) ON DELETE CASCADE,
  attempts INTEGER NOT NULL DEFAULT 0,
  best_score INTEGER NOT NULL DEFAULT 0 CHECK (best_score BETWEEN 0 AND 100),
  total_xp INTEGER NOT NULL DEFAULT 0 CHECK (total_xp >= 0),
  competency_scores_json JSONB NOT NULL DEFAULT '{}'::jsonb,
  completed_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (seller_id, mission_id)
);

CREATE INDEX IF NOT EXISTS idx_game_sessions_seller_status
  ON public.game_sessions(seller_id, status, started_at DESC);

CREATE INDEX IF NOT EXISTS idx_game_session_events_session_created
  ON public.game_session_events(session_id, created_at);

CREATE INDEX IF NOT EXISTS idx_game_missions_company_status
  ON public.game_missions(company_id, status);

DROP TRIGGER IF EXISTS set_game_missions_updated_at ON public.game_missions;
CREATE TRIGGER set_game_missions_updated_at
BEFORE UPDATE ON public.game_missions
FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

DROP TRIGGER IF EXISTS set_game_sessions_updated_at ON public.game_sessions;
CREATE TRIGGER set_game_sessions_updated_at
BEFORE UPDATE ON public.game_sessions
FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();

DROP TRIGGER IF EXISTS set_seller_game_mission_progress_updated_at ON public.seller_game_mission_progress;
CREATE TRIGGER set_seller_game_mission_progress_updated_at
BEFORE UPDATE ON public.seller_game_mission_progress
FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
