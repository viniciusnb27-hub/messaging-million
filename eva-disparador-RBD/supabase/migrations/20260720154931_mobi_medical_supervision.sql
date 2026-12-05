-- Gestão comercial por equipe. A receita e as comissões efetivamente pagas
-- continuam sendo calculadas e fechadas pelo ERP; esta estrutura define a
-- hierarquia comercial e as faixas de acompanhamento.
CREATE TABLE public.commercial_teams (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  empresa_id uuid NOT NULL REFERENCES public.crm_empresas(id) ON DELETE CASCADE,
  name text NOT NULL,
  supervisor_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  manager_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  franchise_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  monthly_goal_commission_cents bigint CHECK (monthly_goal_commission_cents IS NULL OR monthly_goal_commission_cents >= 0),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (empresa_id, name)
);

CREATE TABLE public.commercial_team_members (
  team_id uuid NOT NULL REFERENCES public.commercial_teams(id) ON DELETE CASCADE,
  seller_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (team_id, seller_user_id)
);

CREATE TABLE public.commercial_commission_tiers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  team_id uuid NOT NULL REFERENCES public.commercial_teams(id) ON DELETE CASCADE,
  minimum_goal_percent numeric(7,2) NOT NULL CHECK (minimum_goal_percent >= 0),
  commission_rate_bps integer NOT NULL CHECK (commission_rate_bps BETWEEN 0 AND 10000),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (team_id, minimum_goal_percent)
);

CREATE INDEX commercial_teams_empresa_idx ON public.commercial_teams (empresa_id) WHERE active;
CREATE INDEX commercial_teams_supervisor_idx ON public.commercial_teams (supervisor_user_id) WHERE active;
CREATE INDEX commercial_team_members_seller_idx ON public.commercial_team_members (seller_user_id) WHERE active;
CREATE INDEX commercial_commission_tiers_team_idx ON public.commercial_commission_tiers (team_id, minimum_goal_percent) WHERE active;

CREATE OR REPLACE FUNCTION private.commercial_team_can_view(requested_team_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, private
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.commercial_teams team
    WHERE team.id = requested_team_id
      AND (
        team.supervisor_user_id = (SELECT auth.uid())
        OR team.manager_user_id = (SELECT auth.uid())
        OR team.franchise_user_id = (SELECT auth.uid())
        OR EXISTS (
          SELECT 1
          FROM public.crm_empresa_members member
          WHERE member.empresa_id = team.empresa_id
            AND member.user_id = (SELECT auth.uid())
            AND member.active
            AND member.role IN ('admin', 'operator')
        )
        OR private.has_role((SELECT auth.uid()), 'admin'::public.app_role)
      )
  );
$$;

CREATE OR REPLACE FUNCTION private.commercial_team_can_manage(requested_team_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, private
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.commercial_teams team
    WHERE team.id = requested_team_id
      AND (
        private.has_role((SELECT auth.uid()), 'admin'::public.app_role)
        OR EXISTS (
          SELECT 1
          FROM public.crm_empresa_members member
          WHERE member.empresa_id = team.empresa_id
            AND member.user_id = (SELECT auth.uid())
            AND member.active
            AND member.role = 'admin'
        )
      )
  );
$$;

REVOKE ALL ON FUNCTION private.commercial_team_can_view(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.commercial_team_can_manage(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION private.commercial_team_can_view(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.commercial_team_can_manage(uuid) TO authenticated;

ALTER TABLE public.commercial_teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_team_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.commercial_commission_tiers ENABLE ROW LEVEL SECURITY;

CREATE POLICY commercial_teams_select ON public.commercial_teams
  FOR SELECT TO authenticated USING (private.commercial_team_can_view(id));
CREATE POLICY commercial_teams_manage ON public.commercial_teams
  FOR ALL TO authenticated
  USING (private.commercial_team_can_manage(id))
  WITH CHECK (private.commercial_team_can_manage(id));

CREATE POLICY commercial_team_members_select ON public.commercial_team_members
  FOR SELECT TO authenticated USING (private.commercial_team_can_view(team_id));
CREATE POLICY commercial_team_members_manage ON public.commercial_team_members
  FOR ALL TO authenticated
  USING (private.commercial_team_can_manage(team_id))
  WITH CHECK (private.commercial_team_can_manage(team_id));

CREATE POLICY commercial_commission_tiers_select ON public.commercial_commission_tiers
  FOR SELECT TO authenticated USING (private.commercial_team_can_view(team_id));
CREATE POLICY commercial_commission_tiers_manage ON public.commercial_commission_tiers
  FOR ALL TO authenticated
  USING (private.commercial_team_can_manage(team_id))
  WITH CHECK (private.commercial_team_can_manage(team_id));

GRANT SELECT, INSERT, UPDATE, DELETE ON public.commercial_teams TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.commercial_team_members TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.commercial_commission_tiers TO authenticated;

-- The Mobi bootstrap data is only valid in installations that already contain
-- the referenced tenant and user. Keeping it conditional makes a clean
-- database reset reproducible without inventing an auth user or tenant.
INSERT INTO public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
SELECT empresa.id,
       profile.id,
       'operator',
       '{"commercial_management": true}'::jsonb,
       true
FROM public.crm_empresas empresa
JOIN public.profiles profile ON profile.id = '7d79bcab-ac10-4fbb-aa0c-e4e2f785fffd'
WHERE empresa.id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
ON CONFLICT (empresa_id, user_id) DO UPDATE
SET role = 'operator',
    permissions = COALESCE(public.crm_empresa_members.permissions, '{}'::jsonb) || EXCLUDED.permissions,
    active = true,
    updated_at = now();

INSERT INTO public.commercial_teams (empresa_id, name, supervisor_user_id)
SELECT empresa.id,
       'Equipe Home Office MobiMedical',
       profile.id
FROM public.crm_empresas empresa
JOIN public.profiles profile ON profile.id = '7d79bcab-ac10-4fbb-aa0c-e4e2f785fffd'
WHERE empresa.id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
ON CONFLICT (empresa_id, name) DO UPDATE
SET supervisor_user_id = EXCLUDED.supervisor_user_id,
    active = true,
    updated_at = now();

INSERT INTO public.commercial_commission_tiers (team_id, minimum_goal_percent, commission_rate_bps)
SELECT team.id, tier.minimum_goal_percent, tier.commission_rate_bps
FROM public.commercial_teams team
CROSS JOIN (
  VALUES
    (70.00::numeric, 500),
    (85.00::numeric, 1000),
    (100.00::numeric, 1500),
    (115.00::numeric, 2000),
    (130.00::numeric, 2500),
    (150.00::numeric, 3000)
) AS tier(minimum_goal_percent, commission_rate_bps)
WHERE team.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
  AND team.name = 'Equipe Home Office MobiMedical'
ON CONFLICT (team_id, minimum_goal_percent) DO UPDATE
SET commission_rate_bps = EXCLUDED.commission_rate_bps,
    active = true,
    updated_at = now();
