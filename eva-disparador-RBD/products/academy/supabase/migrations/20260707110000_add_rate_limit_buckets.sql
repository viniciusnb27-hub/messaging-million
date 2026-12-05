CREATE TABLE IF NOT EXISTS public.rate_limit_buckets (
  key TEXT PRIMARY KEY,
  count INTEGER NOT NULL DEFAULT 0,
  reset_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_rate_limit_buckets_reset_at ON public.rate_limit_buckets(reset_at);

DROP TRIGGER IF EXISTS set_rate_limit_buckets_updated_at ON public.rate_limit_buckets;
CREATE TRIGGER set_rate_limit_buckets_updated_at
BEFORE UPDATE ON public.rate_limit_buckets
FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
