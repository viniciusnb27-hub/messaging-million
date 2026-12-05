begin;

create or replace function private.crm_default_empresa_id()
returns uuid
language sql
stable
security definer
set search_path = public, private
as $$
  select id
  from public.crm_empresas
  where slug = 'yatta-comercial'
  limit 1;
$$;

revoke all on function private.crm_default_empresa_id() from public, anon, authenticated;

create or replace function private.crm_assign_conversation_empresa()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_empresa_id uuid;
begin
  if new.empresa_id is not null then
    return new;
  end if;

  select member.empresa_id
    into v_empresa_id
  from public.agents agent
  join public.crm_empresa_members member
    on member.user_id = agent.user_id
   and member.active
  where agent.id = new.agent_id
  order by member.empresa_id
  limit 1;

  new.empresa_id := coalesce(v_empresa_id, private.crm_default_empresa_id());

  if new.empresa_id is null then
    raise exception 'A empresa deve ser informada para a conversa';
  end if;

  return new;
end;
$$;

revoke all on function private.crm_assign_conversation_empresa() from public, anon, authenticated;

drop trigger if exists crm_assign_conversation_empresa on public.conversations;
create trigger crm_assign_conversation_empresa
before insert on public.conversations
for each row execute function private.crm_assign_conversation_empresa();

create or replace function private.crm_assign_campaign_empresa()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_empresas uuid[];
begin
  if new.empresa_id is not null then
    return new;
  end if;

  select array_agg(member.empresa_id order by member.empresa_id)
    into v_empresas
  from public.crm_empresa_members member
  where member.user_id = new.user_id
    and member.active;

  if cardinality(v_empresas) = 1 then
    new.empresa_id := v_empresas[1];
  elsif coalesce(cardinality(v_empresas), 0) = 0 then
    new.empresa_id := private.crm_default_empresa_id();
  else
    raise exception 'A empresa deve ser informada para usuários com mais de uma empresa';
  end if;

  if new.empresa_id is null then
    raise exception 'A empresa deve ser informada para a campanha';
  end if;

  return new;
end;
$$;

revoke all on function private.crm_assign_campaign_empresa() from public, anon, authenticated;

commit;
