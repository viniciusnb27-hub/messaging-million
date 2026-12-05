ALTER TYPE public.app_role ADD VALUE IF NOT EXISTS 'seller';

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS active boolean NOT NULL DEFAULT true;