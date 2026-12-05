CREATE TABLE IF NOT EXISTS public.ai_generation_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID REFERENCES public.sellers(id) ON DELETE SET NULL,
  session_id UUID REFERENCES public.simulation_sessions(id) ON DELETE SET NULL,
  feature TEXT NOT NULL,
  model TEXT,
  status TEXT NOT NULL CHECK (status IN ('success', 'error', 'skipped')),
  error_message TEXT,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_ai_generation_logs_seller_created
  ON public.ai_generation_logs (seller_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_ai_generation_logs_feature_created
  ON public.ai_generation_logs (feature, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_ai_generation_logs_status_created
  ON public.ai_generation_logs (status, created_at DESC);
