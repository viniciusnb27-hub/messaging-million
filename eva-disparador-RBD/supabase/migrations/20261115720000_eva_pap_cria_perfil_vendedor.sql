-- PAP cria o perfil de vendedor quando falta (corrige seller_profile_missing em /admin/users).
--
-- Problema: eva_user_field_mode_set (20261114000000) recusava com seller_profile_missing todo usuário sem
-- linha em private.eva_sales_seller_profiles, e nenhuma RPC cria essa linha. Na MobiMedical, 3 de 4
-- vendedores estavam assim e o C-Level não conseguia ligar o PAP.
--
-- O que muda (aditivo; sem flag nova, vale sob eva.users_employment_link):
--   1. eva_user_field_mode_set: sem perfil e p_enabled = true cria o perfil (work_mode = 'field',
--      active = true, employment_type = vínculo atual de private.eva_user_employment_links em minúsculas,
--      como o legado: clt/pj/mei). Sem vínculo registrado recusa com a dica employment_link_missing (o
--      dono quer o vínculo sempre registrado). Histórico igual ao de hoje, com before_state {"workMode":null}.
--      Sem perfil e p_enabled = false: status unchanged, nada é criado.
--   2. Unidade de negócio: o perfil novo recebe a BU ativa da empresa quando ela tem uma só; com zero ou
--      várias fica NULL e a comissão do vendedor fica pendente até definir a unidade (o plano semanal casa
--      por BU). eva_user_work_profile_list passa a devolver businessUnitMissing e a tela avisa
--      "comissão pendente: definir unidade".
-- Atenção: o perfil novo nasce active = true e, por isso, entra no round-robin do CRM e no fechamento
-- semanal de comissão. employment_type é gravado só na criação (primeiro "ligar PAP"); eva_user_employment_set
-- não sincroniza o perfil, porque a comissão passa a ler o vínculo do C-Level direto a partir de 16/11/2026
-- (20261115730000, decisão do dono).
-- O que NÃO muda: eva_user_employment_set, grants (authenticated/service_role), guardas, tabelas, regra da auditoria de venda.
-- Rollback: forward-fix.

begin;

-- SECURITY DEFINER (justificativa): perfil de vendedor, vínculo e histórico ficam em private, fora do
-- alcance do authenticated. O corpo confere login, flag e C-Level ou org.manage na própria empresa
-- (private.eva_user_work_can_read) e só devolve membros da empresa pedida.
create or replace function public.eva_user_work_profile_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_uid uuid := (select auth.uid());
  v_users jsonb;
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para ver o cadastro.' using errcode = '42501';
  end if;
  if not private.eva_user_work_can_read(p_empresa_id) then
    raise exception 'Sem acesso a esta empresa.' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'userId', m.user_id,
      'name', profile.name,
      'email', profile.email,
      'role', m.role::text,
      'active', coalesce(m.active, false) and coalesce(profile.active, false),
      'hasSellerProfile', seller.seller_user_id is not null,
      'businessUnitMissing', seller.seller_user_id is not null and seller.business_unit_id is null,
      'sellerActive', coalesce(seller.active, false),
      'workMode', seller.work_mode,
      'fieldEnabled', coalesce(seller.work_mode = 'field', false),
      'commissionEmploymentType', seller.employment_type,
      'employment', case when link.user_id is null then null else jsonb_build_object(
        'type', link.employment_type,
        'startedAt', link.started_at,
        'cnpj', link.cnpj_digits,
        'updatedAt', link.updated_at,
        'updatedBy', link.updated_by,
        'updatedByName', editor.name) end
    ) order by lower(coalesce(profile.name, profile.email, '')), m.user_id), '[]'::jsonb)
    into v_users
    from public.crm_empresa_members m
    left join public.profiles profile on profile.id = m.user_id
    left join private.eva_sales_seller_profiles seller
      on seller.empresa_id = m.empresa_id and seller.seller_user_id = m.user_id
    left join private.eva_user_employment_links link
      on link.empresa_id = m.empresa_id and link.user_id = m.user_id
    left join public.profiles editor on editor.id = link.updated_by
   where m.empresa_id = p_empresa_id;
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'canEdit', private.eva_is_c_level_owner(v_uid),
    'users', v_users);
end;
$fn$;
revoke all on function public.eva_user_work_profile_list(uuid) from public, anon;
grant execute on function public.eva_user_work_profile_list(uuid) to authenticated, service_role;


-- SECURITY DEFINER (justificativa): grava em private.eva_sales_seller_profiles e no histórico, que o
-- authenticated não alcança. private.eva_user_work_assert_write confere login, C-Level dono, flag e que o
-- usuário é membro da empresa; a franquia recebe 42501.
create or replace function public.eva_user_field_mode_set(
  p_empresa_id uuid, p_user_id uuid, p_enabled boolean, p_reason text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $fn$
declare
  v_uid uuid;
  v_profile private.eva_sales_seller_profiles;
  v_link_type text;
  v_bu uuid;
  v_bu_count integer;
  v_previous text;
  v_next text;
begin
  v_uid := private.eva_user_work_assert_write(p_empresa_id, p_user_id);
  -- Serializa gravações do mesmo usuário (o primeiro vínculo ainda não tem linha para travar).
  perform pg_advisory_xact_lock(hashtextextended('eva_user_work:' || p_empresa_id::text || ':' || p_user_id::text, 0));
  if p_enabled is null then
    raise exception 'Informe se o PAP fica ligado ou desligado.' using errcode = '22023', hint = 'invalid_value';
  end if;
  select * into v_profile from private.eva_sales_seller_profiles
   where empresa_id = p_empresa_id and seller_user_id = p_user_id
   for update;
  if not found then
    if not p_enabled then
      return jsonb_build_object('status', 'unchanged', 'userId', p_user_id,
        'workMode', null, 'fieldEnabled', false);
    end if;
    if not exists (select 1 from public.crm_empresa_members m
                    where m.empresa_id = p_empresa_id and m.user_id = p_user_id and m.active) then
      raise exception 'Só é possível criar o perfil de vendedor de membro ativo.' using errcode = '22023',
        hint = 'member_inactive';
    end if;
    select l.employment_type into v_link_type from private.eva_user_employment_links l
     where l.empresa_id = p_empresa_id and l.user_id = p_user_id;
    if v_link_type is null then
      raise exception 'Marque o vínculo (CLT, PJ ou MEI) antes de ligar o PAP.' using errcode = '22023',
        hint = 'employment_link_missing';
    end if;
    -- BU: a única ativa da empresa; com zero ou várias fica NULL (comissão pendente até definir a unidade).
    select (array_agg(b.id))[1], count(*)::integer into v_bu, v_bu_count
      from private.eva_business_units b where b.empresa_id = p_empresa_id and b.active;
    if v_bu_count <> 1 then v_bu := null; end if;
    insert into private.eva_sales_seller_profiles(empresa_id, seller_user_id, business_unit_id, employment_type,
      work_mode, active)
    values (p_empresa_id, p_user_id, v_bu, lower(v_link_type), 'field', true);
    insert into private.eva_user_work_link_events(empresa_id, user_id, kind, before_state, after_state,
      reason, actor_user_id)
    values (p_empresa_id, p_user_id, 'field_mode',
      jsonb_build_object('workMode', null),
      jsonb_build_object('workMode', 'field'),
      nullif(btrim(left(coalesce(p_reason, ''), 500)), ''), v_uid);
    return jsonb_build_object('status', 'updated', 'userId', p_user_id,
      'workMode', 'field', 'fieldEnabled', true, 'profileCreated', true);
  end if;
  if p_enabled then
    v_next := 'field';
  elsif v_profile.work_mode <> 'field' then
    v_next := v_profile.work_mode;
  else
    -- Volta à modalidade anterior ao último "ligar" (interno por padrão).
    select ev.before_state ->> 'workMode' into v_previous
      from private.eva_user_work_link_events ev
     where ev.empresa_id = p_empresa_id and ev.user_id = p_user_id and ev.kind = 'field_mode'
       and ev.after_state ->> 'workMode' = 'field'
     order by ev.seq desc
     limit 1;
    v_next := case when v_previous in ('internal', 'home_office') then v_previous else 'internal' end;
  end if;
  if v_next = v_profile.work_mode then
    return jsonb_build_object('status', 'unchanged', 'userId', p_user_id,
      'workMode', v_next, 'fieldEnabled', v_next = 'field');
  end if;
  update private.eva_sales_seller_profiles
     set work_mode = v_next
   where empresa_id = p_empresa_id and seller_user_id = p_user_id;
  insert into private.eva_user_work_link_events(empresa_id, user_id, kind, before_state, after_state,
    reason, actor_user_id)
  values (p_empresa_id, p_user_id, 'field_mode',
    jsonb_build_object('workMode', v_profile.work_mode),
    jsonb_build_object('workMode', v_next),
    nullif(btrim(left(coalesce(p_reason, ''), 500)), ''), v_uid);
  return jsonb_build_object('status', 'updated', 'userId', p_user_id,
    'workMode', v_next, 'fieldEnabled', v_next = 'field');
end;
$fn$;
revoke all on function public.eva_user_field_mode_set(uuid, uuid, boolean, text) from public, anon;
grant execute on function public.eva_user_field_mode_set(uuid, uuid, boolean, text) to authenticated, service_role;

commit;
