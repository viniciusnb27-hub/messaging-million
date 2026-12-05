begin;

-- Academy, produto da EVA (codigo ACADEMY): trilha por produto, conteudo por
-- empresa e progresso da equipe para o EVA Flow.
--
-- Aditiva. Nada muda para o app do Academy (academy_app) nem para a trava de
-- liberacao de leads (academy.eva_lead_release_policies segue vazia = off).
--
--   * academy.training_modules.product_code: produto da trilha, codigo de
--     public.eva_products (MOBIMEDICAL, MOBIPEDIDOS, FREEMOBI...). Nulo = trilha
--     geral. Os modulos atuais ficam nulos; quem define a trilha e o dono do conteudo.
--   * academy.training_modules.empresa_id: dono do conteudo. Nulo = catalogo da
--     Yatta, visto por todas as empresas; preenchido = conteudo proprio daquela
--     empresa cliente (Academy vendido por tenant). Nenhum modulo atual muda.
--   * public.eva_academy_team_progress(empresa): por vendedor e por trilha,
--     modulos concluidos (do catalogo Yatta + os da empresa), aulas vistas,
--     ultima atividade, nota, nivel e aprovacao. Mesmo recorte de
--     public.eva_academy_lead_release_status: gestor ve a equipe, vendedor ve so a si.
--
-- SECURITY DEFINER: o schema academy nao e concedido a authenticated (nao esta
-- no PostgREST). A funcao confere o membro da empresa com auth.uid(), devolve
-- so contagens e EXECUTE vai apenas para authenticated e service_role.
--
-- Nada e aplicado em producao sem o dono pedir. Rollback: forward-fix.

alter table academy.training_modules
  add column if not exists product_code text references public.eva_products(code) on update cascade on delete restrict,
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete restrict;

create index if not exists training_modules_empresa_idx
  on academy.training_modules(empresa_id)
  where empresa_id is not null;

comment on column academy.training_modules.product_code is
  'Trilha do modulo: public.eva_products.code (MOBIMEDICAL, MOBIPEDIDOS, FREEMOBI...). Nulo = trilha geral.';
comment on column academy.training_modules.empresa_id is
  'Dono do conteudo: nulo = catalogo da Yatta (todas as empresas); preenchido = conteudo proprio da empresa cliente.';

create or replace function public.eva_academy_team_progress(p_empresa_id uuid)
returns table(
  seller_user_id uuid,
  seller_name text,
  trilha text,
  enrolled boolean,
  modules_total integer,
  modules_completed integer,
  lessons_completed integer,
  last_activity_at timestamptz,
  score_total integer,
  current_level integer,
  approved boolean,
  certified_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_manager boolean;
begin
  if v_actor is null or not private.eva_is_member(p_empresa_id, v_actor) then
    raise exception 'Company membership required' using errcode = '42501';
  end if;
  v_manager := exists (
      select 1 from public.crm_empresa_members em
      where em.empresa_id = p_empresa_id and em.user_id = v_actor and em.active and em.role = 'admin'
    )
    or exists (
      select 1 from public.user_roles r
      where r.user_id = v_actor and r.role::text in ('admin', 'supervisor', 'sales_manager', 'c_level')
    );

  return query
  with trilhas as (
    select coalesce(m.product_code, 'GERAL') as trilha, count(*)::integer as total
    from academy.training_modules m
    where m.empresa_id is null or m.empresa_id = p_empresa_id
    group by 1
    union all
    select 'GERAL', 0
    where not exists (
      select 1 from academy.training_modules m
      where m.empresa_id is null or m.empresa_id = p_empresa_id
    )
  ),
  equipe as (
    select em.user_id, coalesce(ap.name, pp.name) as name, s.id as seller_id,
      s.score_total, s.current_level, s.approved, s.certified_at
    from public.crm_empresa_members em
    left join public.profiles pp on pp.id = em.user_id
    left join academy.profiles ap on ap.user_id = em.user_id
    left join academy.sellers s on s.profile_id = ap.id
    where em.empresa_id = p_empresa_id
      and em.active
      and em.role in ('seller', 'admin')
      and (v_manager or em.user_id = v_actor)
  )
  select e.user_id,
    e.name,
    t.trilha,
    e.seller_id is not null,
    t.total,
    (select count(*)::integer
      from academy.seller_module_progress mp
      join academy.training_modules m on m.id = mp.module_id
      where mp.seller_id = e.seller_id and mp.status = 'completed'
        and coalesce(m.product_code, 'GERAL') = t.trilha
        and (m.empresa_id is null or m.empresa_id = p_empresa_id)),
    (select count(*)::integer
      from academy.seller_lesson_progress lp
      join academy.lessons l on l.id = lp.lesson_id
      join academy.training_modules m on m.id = l.module_id
      where lp.seller_id = e.seller_id
        and coalesce(m.product_code, 'GERAL') = t.trilha
        and (m.empresa_id is null or m.empresa_id = p_empresa_id)),
    (select max(x.at) from (
        select mp.updated_at as at
        from academy.seller_module_progress mp
        join academy.training_modules m on m.id = mp.module_id
        where mp.seller_id = e.seller_id and coalesce(m.product_code, 'GERAL') = t.trilha
          and (m.empresa_id is null or m.empresa_id = p_empresa_id)
        union all
        select lp.watched_at
        from academy.seller_lesson_progress lp
        join academy.lessons l on l.id = lp.lesson_id
        join academy.training_modules m on m.id = l.module_id
        where lp.seller_id = e.seller_id and coalesce(m.product_code, 'GERAL') = t.trilha
          and (m.empresa_id is null or m.empresa_id = p_empresa_id)
      ) x),
    round(e.score_total)::integer,
    e.current_level,
    e.approved,
    e.certified_at
  from equipe e
  cross join trilhas t
  order by 2, 3;
end;
$$;

comment on function public.eva_academy_team_progress(uuid) is
  'Progresso do Academy (produto ACADEMY) por vendedor e trilha (EVA Flow / Gestao Academy). Gestor ve a equipe; vendedor ve so a si.';

revoke all on function public.eva_academy_team_progress(uuid) from public, anon;
grant execute on function public.eva_academy_team_progress(uuid) to authenticated, service_role;

commit;
