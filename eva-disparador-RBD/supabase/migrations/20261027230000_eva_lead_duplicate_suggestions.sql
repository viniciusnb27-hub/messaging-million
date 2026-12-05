-- Noite N8 (item 29): fila de sugestões de leads duplicados por telefone ou CPF.
--
-- * public.eva_lead_duplicate_suggestions: um par (lead_a < lead_b) por empresa e motivo.
--   Só leitura para quem enxerga a empresa; a escrita passa só pelas RPCs abaixo.
-- * eva_lead_duplicates_scan: acha pares com o mesmo telefone (11 últimos dígitos do contato)
--   ou o mesmo CPF (documento privado) e grava sugestões novas. Não mexe em lead nenhum.
-- * eva_lead_duplicates_list: lista pendentes (opcionalmente de um lead), sem telefone nem CPF.
-- * eva_lead_duplicate_dismiss: descarta a sugestão ("não é a mesma pessoa").
-- * eva_lead_duplicate_merge: mescla atrás da flag eva.lead_merge_auto (nasce DESLIGADA).
--   Usa public.eva_diretoria_merge_leads (frente F7). Se ela ainda não existe no banco, a
--   função devolve 'merge_function_missing' e não faz nada: fica pronta para quando a F7 entrar.
--   Assinatura esperada (documentada no relatório noite-n8):
--   eva_diretoria_merge_leads(p_empresa_id uuid, p_survivor_lead_id uuid,
--   p_duplicate_lead_id uuid, p_reason text, p_idempotency_key text) returns jsonb
-- Aditiva. Nenhum efeito externo.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
  -- dono: Ederson (liga e desliga a mescla automática de duplicados)
  ('eva.lead_merge_auto',false,'{"match_kinds":["phone","cpf"]}'::jsonb)
on conflict (flag_key) do nothing;

create table public.eva_lead_duplicate_suggestions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_a uuid not null references public.crm_leads(id) on delete cascade,
  lead_b uuid not null references public.crm_leads(id) on delete cascade,
  match_kind text not null check (match_kind in ('phone','cpf')),
  status text not null default 'pending' check (status in ('pending','merged','dismissed')),
  detected_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolved_by uuid,
  check (lead_a < lead_b),
  unique (empresa_id, lead_a, lead_b, match_kind)
);
create index eva_lead_duplicate_suggestions_pending_idx
  on public.eva_lead_duplicate_suggestions (empresa_id, status, detected_at desc);
create index eva_lead_duplicate_suggestions_lead_idx
  on public.eva_lead_duplicate_suggestions (empresa_id, lead_a, lead_b);

alter table public.eva_lead_duplicate_suggestions enable row level security;
revoke all on public.eva_lead_duplicate_suggestions from anon, authenticated;
grant select on public.eva_lead_duplicate_suggestions to authenticated;
grant all on public.eva_lead_duplicate_suggestions to service_role;
create policy eva_patient_auth_lock on public.eva_lead_duplicate_suggestions
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy "CRM members read duplicate suggestions"
  on public.eva_lead_duplicate_suggestions for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));

-- SECURITY DEFINER (justificativa): lê o documento privado (private.eva_customer_documents) e
-- grava a fila, que o chamador não acessa direto. Checa crm_has_empresa_access por dentro;
-- sem EXECUTE para anon.
create or replace function public.eva_lead_duplicates_scan(p_empresa_id uuid, p_limit integer default 200)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 200), 1), 1000);
  v_new integer := 0;
begin
  if auth.role() is distinct from 'service_role' and not private.crm_has_empresa_access(p_empresa_id) then
    raise exception 'Duplicate scan access denied' using errcode = '42501';
  end if;

  with phones as (
    select l.id as lead_id, right(regexp_replace(l.contact_number, '\D', '', 'g'), 11) as k
      from public.crm_leads l
     where l.empresa_id = p_empresa_id
       and length(regexp_replace(coalesce(l.contact_number, ''), '\D', '', 'g')) >= 10
  ), phone_pairs as (
    select a.lead_id as lead_a, b.lead_id as lead_b, 'phone'::text as kind
      from phones a join phones b on a.k = b.k and a.lead_id < b.lead_id
  ), cpf_pairs as (
    select a.lead_id as lead_a, b.lead_id as lead_b, 'cpf'::text as kind
      from private.eva_customer_documents a
      join private.eva_customer_documents b
        on b.empresa_id = a.empresa_id and b.kind = 'cpf' and b.document = a.document and a.lead_id < b.lead_id
     where a.empresa_id = p_empresa_id and a.kind = 'cpf'
  ), found as (
    select * from phone_pairs union select * from cpf_pairs
  ), ins as (
    insert into public.eva_lead_duplicate_suggestions (empresa_id, lead_a, lead_b, match_kind)
    select p_empresa_id, f.lead_a, f.lead_b, f.kind from found f limit v_limit
    on conflict do nothing
    returning 1
  )
  select count(*) into v_new from ins;

  return jsonb_build_object('newSuggestions', v_new, 'externalEffects', false);
end;
$$;

create or replace function public.eva_lead_duplicates_list(
  p_empresa_id uuid, p_lead_id uuid default null, p_limit integer default 50
) returns jsonb
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id, 'matchKind', s.match_kind, 'detectedAt', s.detected_at,
      'leadA', jsonb_build_object('id', a.id, 'name', coalesce(a.contact_name, 'Sem nome'), 'createdAt', a.created_at),
      'leadB', jsonb_build_object('id', b.id, 'name', coalesce(b.contact_name, 'Sem nome'), 'createdAt', b.created_at)
    ) order by s.detected_at desc), '[]'::jsonb)
  from (
    select * from public.eva_lead_duplicate_suggestions x
     where x.empresa_id = p_empresa_id and x.status = 'pending'
       and (p_lead_id is null or p_lead_id in (x.lead_a, x.lead_b))
     order by x.detected_at desc
     limit least(greatest(coalesce(p_limit, 50), 1), 200)
  ) s
  join public.crm_leads a on a.id = s.lead_a
  join public.crm_leads b on b.id = s.lead_b
$$;

-- SECURITY DEFINER (justificativa): atualiza a fila, que o chamador só lê. Checa
-- crm_has_empresa_access por dentro; sem EXECUTE para anon.
create or replace function public.eva_lead_duplicate_dismiss(p_empresa_id uuid, p_suggestion_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_count integer;
begin
  if auth.role() is distinct from 'service_role' and not private.crm_has_empresa_access(p_empresa_id) then
    raise exception 'Duplicate dismiss access denied' using errcode = '42501';
  end if;
  update public.eva_lead_duplicate_suggestions
     set status = 'dismissed', resolved_at = now(), resolved_by = auth.uid()
   where id = p_suggestion_id and empresa_id = p_empresa_id and status = 'pending';
  get diagnostics v_count = row_count;
  return jsonb_build_object('dismissed', v_count > 0);
end;
$$;

-- SECURITY DEFINER (justificativa): chama a mescla da Diretoria (F7) e fecha a sugestão.
-- Só service_role (o agendador do dono); atrás da flag eva.lead_merge_auto, DESLIGADA.
create or replace function public.eva_lead_duplicate_merge(
  p_empresa_id uuid, p_suggestion_id uuid, p_survivor_lead_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  s public.eva_lead_duplicate_suggestions;
  v_dup uuid;
  v_result jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id, 'eva.lead_merge_auto') then
    return jsonb_build_object('merged', false, 'reason', 'merge_disabled');
  end if;
  select * into s from public.eva_lead_duplicate_suggestions
   where id = p_suggestion_id and empresa_id = p_empresa_id and status = 'pending' for update;
  if not found then
    return jsonb_build_object('merged', false, 'reason', 'suggestion_not_pending');
  end if;
  if p_survivor_lead_id not in (s.lead_a, s.lead_b) then
    raise exception 'survivor must be one of the pair' using errcode = '22023';
  end if;
  if to_regprocedure('public.eva_diretoria_merge_leads(uuid,uuid,uuid,text,text)') is null then
    return jsonb_build_object('merged', false, 'reason', 'merge_function_missing');
  end if;
  v_dup := case when p_survivor_lead_id = s.lead_a then s.lead_b else s.lead_a end;
  execute 'select public.eva_diretoria_merge_leads($1,$2,$3,$4,$5)'
    into v_result
    using p_empresa_id, p_survivor_lead_id, v_dup, 'duplicate_' || s.match_kind, 'dupsug:' || s.id::text;
  update public.eva_lead_duplicate_suggestions
     set status = 'merged', resolved_at = now() where id = s.id;
  return jsonb_build_object('merged', true, 'result', v_result, 'externalEffects', false);
end;
$$;

revoke all on function public.eva_lead_duplicates_scan(uuid, integer) from public, anon;
revoke all on function public.eva_lead_duplicates_list(uuid, uuid, integer) from public, anon;
revoke all on function public.eva_lead_duplicate_dismiss(uuid, uuid) from public, anon;
revoke all on function public.eva_lead_duplicate_merge(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_lead_duplicates_scan(uuid, integer) to authenticated, service_role;
grant execute on function public.eva_lead_duplicates_list(uuid, uuid, integer) to authenticated, service_role;
grant execute on function public.eva_lead_duplicate_dismiss(uuid, uuid) to authenticated, service_role;
grant execute on function public.eva_lead_duplicate_merge(uuid, uuid, uuid) to service_role;

commit;
