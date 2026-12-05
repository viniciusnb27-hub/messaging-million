ALTER TABLE public.game_missions
  ADD COLUMN IF NOT EXISTS content_hash TEXT,
  ADD COLUMN IF NOT EXISTS published_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS created_by TEXT;

UPDATE public.game_missions
SET published_at = COALESCE(published_at, created_at)
WHERE status = 'published';

ALTER TABLE public.game_missions
  DROP CONSTRAINT IF EXISTS game_missions_external_id_key;

CREATE UNIQUE INDEX IF NOT EXISTS uq_game_missions_external_version
  ON public.game_missions(external_id, version);

CREATE UNIQUE INDEX IF NOT EXISTS uq_game_missions_one_published_version
  ON public.game_missions(external_id)
  WHERE status = 'published';

ALTER TABLE public.game_sessions
  ADD COLUMN IF NOT EXISTS difficulty TEXT NOT NULL DEFAULT 'guided'
    CHECK (difficulty IN ('guided', 'consultant')),
  ADD COLUMN IF NOT EXISTS checkpoint_version INTEGER NOT NULL DEFAULT 1
    CHECK (checkpoint_version > 0),
  ADD COLUMN IF NOT EXISTS evaluation_json JSONB,
  ADD COLUMN IF NOT EXISTS xp_earned INTEGER NOT NULL DEFAULT 0
    CHECK (xp_earned >= 0),
  ADD COLUMN IF NOT EXISTS last_activity_at TIMESTAMPTZ NOT NULL DEFAULT now();

ALTER TABLE public.game_session_events
  ADD COLUMN IF NOT EXISTS sequence INTEGER;

WITH ranked_events AS (
  SELECT id, ROW_NUMBER() OVER (PARTITION BY session_id ORDER BY created_at, id) AS event_sequence
  FROM public.game_session_events
)
UPDATE public.game_session_events AS events
SET sequence = ranked_events.event_sequence
FROM ranked_events
WHERE events.id = ranked_events.id AND events.sequence IS NULL;

ALTER TABLE public.game_session_events
  ALTER COLUMN sequence SET NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_game_session_events_sequence
  ON public.game_session_events(session_id, sequence);

CREATE TABLE IF NOT EXISTS public.game_profiles (
  seller_id UUID PRIMARY KEY REFERENCES public.sellers(id) ON DELETE CASCADE,
  total_xp INTEGER NOT NULL DEFAULT 0 CHECK (total_xp >= 0),
  preferred_mode TEXT NOT NULL DEFAULT 'guided'
    CHECK (preferred_mode IN ('guided', 'consultant', 'essential')),
  quality_preference TEXT NOT NULL DEFAULT 'auto'
    CHECK (quality_preference IN ('auto', 'high', 'balanced', 'economy')),
  accessibility_preferences JSONB NOT NULL DEFAULT '{}'::jsonb,
  leaderboard_opt_in BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO public.game_profiles (seller_id, total_xp)
SELECT seller_id, COALESCE(SUM(total_xp), 0)::INTEGER
FROM public.seller_game_mission_progress
GROUP BY seller_id
ON CONFLICT (seller_id) DO UPDATE SET
  total_xp = GREATEST(public.game_profiles.total_xp, EXCLUDED.total_xp);

CREATE TABLE IF NOT EXISTS public.game_practice_attempts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  mode TEXT NOT NULL CHECK (mode IN ('duty', 'arena', 'laboratory')),
  challenge_id TEXT NOT NULL,
  choice_id TEXT NOT NULL,
  correct BOOLEAN NOT NULL,
  score INTEGER NOT NULL CHECK (score BETWEEN 0 AND 100),
  competency TEXT NOT NULL,
  xp_earned INTEGER NOT NULL DEFAULT 0 CHECK (xp_earned >= 0),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.game_achievements (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  description TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.seller_game_achievements (
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  achievement_id TEXT NOT NULL REFERENCES public.game_achievements(id) ON DELETE CASCADE,
  source_session_id UUID REFERENCES public.game_sessions(id) ON DELETE SET NULL,
  earned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (seller_id, achievement_id)
);

CREATE TABLE IF NOT EXISTS public.game_analytics_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID REFERENCES public.sellers(id) ON DELETE SET NULL,
  session_id UUID REFERENCES public.game_sessions(id) ON DELETE CASCADE,
  event_name TEXT NOT NULL,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO public.game_achievements (id, title, description) VALUES
  ('asked-before-offering', 'Perguntou Antes de Oferecer', 'Conduziu o diagnóstico antes de apresentar preço.'),
  ('operations-reader', 'Leitor de Operações', 'Conectou pistas da operação à necessidade comercial.'),
  ('nr1-guardian', 'Guardião da NR-1', 'Explicou os limites de NR-1 e SST com segurança.'),
  ('zero-undue-promises', 'Zero Promessa Indevida', 'Concluiu a missão sem criar expectativa clínica ou regulatória incorreta.'),
  ('clear-next-step', 'Próximo Passo Claro', 'Definiu participantes, objetivo e continuidade da conversa.'),
  ('decision-map', 'Mapa Completo do Decisor', 'Identificou quem sente o impacto e quem participa da decisão.'),
  ('duty-complete', 'Plantão em Dia', 'Concluiu os cinco desafios do Plantão Comercial.'),
  ('objection-decoder', 'Objeção Decodificada', 'Concluiu as oito objeções iniciais da Arena.'),
  ('solution-architect', 'Arquiteto de Soluções', 'Concluiu os três casos do Laboratório de Soluções.')
ON CONFLICT (id) DO UPDATE SET
  title = EXCLUDED.title,
  description = EXCLUDED.description;

CREATE INDEX IF NOT EXISTS idx_game_sessions_seller_activity
  ON public.game_sessions(seller_id, last_activity_at DESC);

CREATE INDEX IF NOT EXISTS idx_game_practice_seller_mode
  ON public.game_practice_attempts(seller_id, mode, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_game_practice_challenge_correct
  ON public.game_practice_attempts(seller_id, challenge_id, correct);

CREATE INDEX IF NOT EXISTS idx_game_analytics_name_created
  ON public.game_analytics_events(event_name, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_game_analytics_seller_created
  ON public.game_analytics_events(seller_id, created_at DESC);

DROP TRIGGER IF EXISTS set_game_profiles_updated_at ON public.game_profiles;
CREATE TRIGGER set_game_profiles_updated_at
BEFORE UPDATE ON public.game_profiles
FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
