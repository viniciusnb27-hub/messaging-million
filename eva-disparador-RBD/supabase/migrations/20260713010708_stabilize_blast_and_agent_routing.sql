-- Enum values must be committed before later migrations can safely reference
-- them in indexes, functions, and data updates.
ALTER TYPE public.contact_status ADD VALUE IF NOT EXISTS 'processing';
ALTER TYPE public.contact_status ADD VALUE IF NOT EXISTS 'delivery_unknown';
ALTER TYPE public.contact_status ADD VALUE IF NOT EXISTS 'cancelled';
