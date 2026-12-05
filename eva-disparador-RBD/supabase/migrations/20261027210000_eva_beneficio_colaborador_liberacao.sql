-- Benefício colaborador (Noite N6, item 19).
--
-- Daniel e Michael criam a própria conta de paciente (celular + WhatsApp, como qualquer pessoa).
-- A Eva NUNCA cria conta nem PIN por eles: só registra, de antemão, a LIBERAÇÃO do benefício.
-- A liberação é guardada por hash do CPF (sem CPF, nome completo ou telefone na tabela; só um
-- rótulo curto, ex.: "Daniel"). Quando a conta existir, o serviço marca a liberação como usada;
-- aplicar a cortesia continua sendo o passo oficial da Diretoria (eva_clinic_courtesy_set).
-- Atrás da flag eva.collaborator_benefit, DESLIGADA. Nenhuma mensagem, cobrança ou chamada
-- externa é feita aqui.
--
-- dono: Diretoria (Ederson) liga e desliga a flag eva.collaborator_benefit.
-- SECURITY DEFINER (justificativa): a tabela fica no schema private, fora do alcance da API;
-- as três RPCs precisam lê-la e gravá-la por dentro, com search_path vazio, revoke de public e
-- autorização interna.
-- SECURITY DEFINER: a tabela é do schema private (RLS ligada, sem GRANT); as RPCs da Diretoria
-- autorizam por private.eva_patient_principal_assert e só têm EXECUTE para authenticated; a de
-- baixa só para service_role.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.collaborator_benefit', false)
on conflict (flag_key) do nothing;

create table private.eva_collaborator_benefit_grants (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  label text not null check (char_length(label) between 2 and 40),
  cpf_key_hash text not null check (cpf_key_hash ~ '^[0-9a-f]{64}$'),
  status text not null default 'AGUARDANDO_CONTA' check (status in ('AGUARDANDO_CONTA','LIBERADO','REVOGADO')),
  client_id uuid references public.crm_leads(id),
  created_by uuid not null,
  created_at timestamptz not null default now(),
  claimed_at timestamptz,
  revoked_at timestamptz,
  unique (empresa_id, cpf_key_hash)
);
alter table private.eva_collaborator_benefit_grants enable row level security;
create policy eva_collaborator_benefit_grants_deny on private.eva_collaborator_benefit_grants
  for all using (false) with check (false);
revoke all on private.eva_collaborator_benefit_grants from public, anon, authenticated, service_role;

-- Diretoria: registra (ou revoga) a liberação. Idempotente.
create function public.eva_collaborator_benefit_set(p_empresa uuid, p_label text, p_cpf_key_hash text, p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); g private.eva_collaborator_benefit_grants;
begin
  if p_enabled is null or p_label is null or char_length(btrim(p_label)) not between 2 and 40
     or p_cpf_key_hash is null or p_cpf_key_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'collaborator_benefit_invalid' using errcode='22023'; end if;
  select * into g from private.eva_collaborator_benefit_grants
    where empresa_id=p_empresa and cpf_key_hash=p_cpf_key_hash for update;
  if p_enabled then
    if not private.eva_patient_plan_flag(p_empresa,'eva.collaborator_benefit') then
      raise exception 'collaborator_benefit_disabled' using errcode='42501'; end if;
    if g.id is null then
      insert into private.eva_collaborator_benefit_grants(empresa_id,label,cpf_key_hash,created_by)
        values (p_empresa,btrim(p_label),p_cpf_key_hash,auth.uid()) returning * into g;
      return jsonb_build_object('outcome','CREATED','status',g.status);
    end if;
    if g.status='REVOGADO' then
      update private.eva_collaborator_benefit_grants set status=case when client_id is null then 'AGUARDANDO_CONTA' else 'LIBERADO' end,
        revoked_at=null where id=g.id returning * into g;
      return jsonb_build_object('outcome','REOPENED','status',g.status);
    end if;
    return jsonb_build_object('outcome','EXISTING','status',g.status);
  end if;
  if g.id is null then return jsonb_build_object('outcome','NOT_FOUND'); end if;
  if g.status='REVOGADO' then return jsonb_build_object('outcome','ALREADY_OFF','status',g.status); end if;
  update private.eva_collaborator_benefit_grants set status='REVOGADO', revoked_at=now() where id=g.id;
  return jsonb_build_object('outcome','REVOKED','status','REVOGADO');
end $$;
comment on function public.eva_collaborator_benefit_set(uuid,text,text,boolean) is
  'Registra ou revoga a liberação do benefício colaborador (por hash do CPF). Nunca cria conta nem PIN. DEFINER: tabela privada; autoriza a Diretoria dentro.';

-- Diretoria: lista as liberações (só rótulo e situação).
create function public.eva_collaborator_benefit_list(p_empresa uuid)
returns table(id uuid, label text, status text, created_at timestamptz, claimed_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return query select g.id,g.label,g.status,g.created_at,g.claimed_at
    from private.eva_collaborator_benefit_grants g where g.empresa_id=p_empresa order by g.created_at;
end $$;

-- Serviço: quando a conta do próprio colaborador existe, marca a liberação como usada.
create function public.eva_collaborator_benefit_claim(p_empresa uuid, p_cpf_key_hash text, p_client uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare g private.eva_collaborator_benefit_grants;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'collaborator_benefit_denied' using errcode='42501'; end if;
  if not private.eva_patient_plan_flag(p_empresa,'eva.collaborator_benefit') then
    return jsonb_build_object('outcome','DISABLED'); end if;
  select * into g from private.eva_collaborator_benefit_grants
    where empresa_id=p_empresa and cpf_key_hash=p_cpf_key_hash for update;
  if g.id is null or g.status='REVOGADO' then return jsonb_build_object('outcome','NO_GRANT'); end if;
  if g.status='LIBERADO' then return jsonb_build_object('outcome','EXISTING'); end if;
  if not exists(select 1 from public.crm_leads where id=p_client and empresa_id=p_empresa) then
    return jsonb_build_object('outcome','CLIENT_NOT_FOUND'); end if;
  update private.eva_collaborator_benefit_grants set status='LIBERADO', client_id=p_client, claimed_at=now() where id=g.id;
  return jsonb_build_object('outcome','CLAIMED','clientId',p_client);
end $$;

revoke all on function public.eva_collaborator_benefit_set(uuid,text,text,boolean) from public, anon, authenticated, service_role;
revoke all on function public.eva_collaborator_benefit_list(uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_collaborator_benefit_claim(uuid,text,uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_collaborator_benefit_set(uuid,text,text,boolean) to authenticated;
grant execute on function public.eva_collaborator_benefit_list(uuid) to authenticated;
grant execute on function public.eva_collaborator_benefit_claim(uuid,text,uuid) to service_role;

commit;
