CREATE TABLE IF NOT EXISTS public.seller_lesson_progress (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id UUID NOT NULL REFERENCES public.sellers(id) ON DELETE CASCADE,
  lesson_id UUID NOT NULL REFERENCES public.lessons(id) ON DELETE CASCADE,
  watched_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (seller_id, lesson_id)
);

CREATE INDEX IF NOT EXISTS idx_seller_lesson_progress_seller_lesson
  ON public.seller_lesson_progress(seller_id, lesson_id);
