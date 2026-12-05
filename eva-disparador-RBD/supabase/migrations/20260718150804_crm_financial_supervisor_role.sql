-- Adds the commercial supervisor role. Financial data itself remains in the
-- ERP; this role only controls the CRM experience and the server-side proxy.
ALTER TYPE public.app_role ADD VALUE IF NOT EXISTS 'supervisor';
