-- Bússola: base de fatos, decisões, metas, pendências, riscos e ideias da empresa, para pessoas e
-- para IA. Fase 1: tabela, regras no banco, RPCs e leitura pela IA. Sem embeddings.
--
-- * Flag eva.bussola_gestao nasce OFF. Ela decide só a tela; as RPCs já exigem acesso.
-- * Sigilo: visibility='owner' só é lido pelo dono em private.eva_c_level_owner. Ter admin ou
--   c_level não basta. As tabelas ficam em private, sem grant para nenhum papel da API, e todo
--   acesso passa pelas RPCs abaixo.
-- * A IA propõe, a pessoa confirma: registro de autor 'ai' nunca nasce active.
-- * Fato e decisão active exigem fonte e quem confirmou. Pendência active exige responsável e prazo.
-- * Ativar um registro que substitui outro marca o anterior como superseded.
--
-- Só aditiva: uma flag, duas tabelas e funções novas. Nada liga sozinho.
-- Não aplicar em produção sem o dono pedir. Rollback: forward-fix.

begin;

-- dono: Ederson (Diretoria) liga e desliga, depois de conferir a tela e a carga inicial.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.bussola_gestao',false)
on conflict(flag_key) do nothing;

-- ---------------------------------------------------------------------------
-- Tabelas.
-- ---------------------------------------------------------------------------
create table private.eva_bussola_records (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  kind text not null check (kind in ('fact','decision','goal','pending','risk','idea')),
  title text not null check (length(btrim(title)) between 3 and 200),
  body text check (body is null or length(body) <= 8000),
  status text not null default 'proposed'
    check (status in ('proposed','active','superseded','archived')),
  state text,
  state_reason text check (state_reason is null or length(state_reason) <= 2000),
  triage jsonb,
  source text check (source is null or length(source) <= 1000),
  confirmed_by uuid references auth.users(id),
  confirmed_at timestamptz,
  review_on date,
  owner_user_id uuid references auth.users(id),
  due_on date,
  visibility text not null default 'board' check (visibility in ('owner','board','operations')),
  supersedes_id uuid references private.eva_bussola_records(id),
  goal_id uuid references private.eva_bussola_records(id),
  author_user_id uuid references auth.users(id),
  author_kind text not null default 'person' check (author_kind in ('person','ai')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint eva_bussola_state_by_kind check (
    (kind = 'pending' and state in ('open','in_progress','done'))
    or (kind = 'idea' and state in ('new','now','after_gate','no'))
    or (kind not in ('pending','idea') and state is null)
  ),
  constraint eva_bussola_active_needs_proof check (
    status <> 'active' or kind not in ('fact','decision')
    or (nullif(btrim(source),'') is not null and confirmed_by is not null and confirmed_at is not null)
  ),
  constraint eva_bussola_active_pending_needs_owner check (
    status <> 'active' or kind <> 'pending' or (owner_user_id is not null and due_on is not null)
  ),
  constraint eva_bussola_not_self check (supersedes_id is distinct from id and goal_id is distinct from id)
);

create index eva_bussola_records_list_idx on private.eva_bussola_records(empresa_id,status,kind);
create index eva_bussola_records_due_idx on private.eva_bussola_records(empresa_id,due_on) where kind = 'pending';
create index eva_bussola_records_supersedes_idx on private.eva_bussola_records(supersedes_id) where supersedes_id is not null;

create table private.eva_bussola_audit (
  id bigint generated always as identity primary key,
  record_id uuid not null,
  empresa_id uuid not null,
  action text not null,
  actor_user_id uuid,
  before_value jsonb,
  after_value jsonb,
  created_at timestamptz not null default now()
);

create index eva_bussola_audit_record_idx on private.eva_bussola_audit(record_id,created_at);

alter table private.eva_bussola_records enable row level security;
alter table private.eva_bussola_audit enable row level security;
revoke all on table private.eva_bussola_records from public, anon, authenticated, service_role;
revoke all on table private.eva_bussola_audit from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Regras que valem para qualquer escrita, inclusive fora das RPCs.
-- ---------------------------------------------------------------------------
create function private.eva_bussola_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_target private.eva_bussola_records;
begin
  if tg_op = 'INSERT' then
    if new.author_kind = 'ai' and new.status <> 'proposed' then
      raise exception 'BUSSOLA-AI-MUST-PROPOSE' using errcode = '23514';
    end if;
  else
    if new.author_kind is distinct from old.author_kind
       or new.author_user_id is distinct from old.author_user_id
       or new.empresa_id is distinct from old.empresa_id
       or new.kind is distinct from old.kind then
      raise exception 'BUSSOLA-IMMUTABLE-FIELD' using errcode = '23514';
    end if;
    if new.author_kind = 'ai' and new.status = 'active' and new.confirmed_by is null then
      raise exception 'BUSSOLA-AI-NEEDS-PERSON' using errcode = '23514';
    end if;
  end if;

  if new.supersedes_id is not null then
    select * into v_target from private.eva_bussola_records r where r.id = new.supersedes_id;
    if v_target.id is null or v_target.empresa_id <> new.empresa_id or v_target.kind <> new.kind then
      raise exception 'BUSSOLA-SUPERSEDES-MISMATCH' using errcode = '23514';
    end if;
  end if;

  if new.goal_id is not null then
    select * into v_target from private.eva_bussola_records r where r.id = new.goal_id;
    if v_target.id is null or v_target.empresa_id <> new.empresa_id or v_target.kind <> 'goal' then
      raise exception 'BUSSOLA-GOAL-MISMATCH' using errcode = '23514';
    end if;
  end if;

  new.updated_at := now();
  return new;
end;
$$;

revoke all on function private.eva_bussola_guard() from public, anon, authenticated, service_role;

create trigger eva_bussola_guard
before insert or update on private.eva_bussola_records
for each row execute function private.eva_bussola_guard();

create function private.eva_bussola_after_write()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  insert into private.eva_bussola_audit(record_id,empresa_id,action,actor_user_id,before_value,after_value)
  values(new.id,new.empresa_id,lower(tg_op),auth.uid(),
    case when tg_op = 'UPDATE' then to_jsonb(old) end,to_jsonb(new));

  if new.status = 'active' and new.supersedes_id is not null
     and (tg_op = 'INSERT' or old.status is distinct from 'active') then
    update private.eva_bussola_records r
    set status = 'superseded'
    where r.id = new.supersedes_id and r.status = 'active';
  end if;

  return null;
end;
$$;

revoke all on function private.eva_bussola_after_write() from public, anon, authenticated, service_role;

create trigger eva_bussola_after_write
after insert or update on private.eva_bussola_records
for each row execute function private.eva_bussola_after_write();

-- ---------------------------------------------------------------------------
-- Acesso.
-- ---------------------------------------------------------------------------
-- Nível do usuário na empresa: owner, board, operations ou null.
-- Membro ativo é exigido em todos os níveis, para a sessão de paciente não entrar.
-- SECURITY DEFINER (justificativa): lê funções de identidade em private, sem EXECUTE para a API.
create function private.eva_bussola_level(p_empresa uuid, p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_empresa is null or p_user is null then null
    when not coalesce(private.eva_is_member(p_empresa,p_user),false) then null
    when coalesce(private.eva_is_active_single_owner(p_user),false) then 'owner'
    when coalesce(private.eva_is_diretoria(p_empresa,p_user),false) then 'board'
    else 'operations'
  end;
$$;

revoke all on function private.eva_bussola_level(uuid,uuid) from public, anon, authenticated, service_role;

create function private.eva_bussola_can_see(p_level text, p_visibility text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case p_visibility
    when 'owner' then p_level = 'owner'
    when 'board' then p_level in ('owner','board')
    when 'operations' then p_level in ('owner','board','operations')
    else false
  end;
$$;

revoke all on function private.eva_bussola_can_see(text,text) from public, anon, authenticated, service_role;

create function private.eva_bussola_require(p_empresa uuid, p_minimum text)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_level(p_empresa,auth.uid());
begin
  if v_level is null or (p_minimum = 'board' and v_level = 'operations') then
    raise exception 'BUSSOLA-403' using errcode = '42501';
  end if;
  return v_level;
end;
$$;

revoke all on function private.eva_bussola_require(uuid,text) from public, anon, authenticated, service_role;

-- Registro que o usuário pode alterar. Oculto e inexistente dão o mesmo erro, para não vazar.
create function private.eva_bussola_load(p_empresa uuid, p_id uuid, p_level text)
returns private.eva_bussola_records
language plpgsql
stable
set search_path = ''
as $$
declare
  v_record private.eva_bussola_records;
begin
  select * into v_record from private.eva_bussola_records r
  where r.id = p_id and r.empresa_id = p_empresa;
  if v_record.id is null or not private.eva_bussola_can_see(p_level,v_record.visibility) then
    raise exception 'BUSSOLA-404' using errcode = 'P0002';
  end if;
  return v_record;
end;
$$;

revoke all on function private.eva_bussola_load(uuid,uuid,text) from public, anon, authenticated, service_role;

create function private.eva_bussola_json(p_record private.eva_bussola_records)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id',p_record.id,'kind',p_record.kind,'title',p_record.title,'body',p_record.body,
    'status',p_record.status,'state',p_record.state,'stateReason',p_record.state_reason,
    'triage',p_record.triage,'source',p_record.source,
    'confirmedBy',p_record.confirmed_by,'confirmedAt',p_record.confirmed_at,
    'confirmedByName',(select pr.name from public.profiles pr where pr.id = p_record.confirmed_by),
    'reviewOn',p_record.review_on,'ownerUserId',p_record.owner_user_id,
    'ownerName',(select pr.name from public.profiles pr where pr.id = p_record.owner_user_id),
    'dueOn',p_record.due_on,'visibility',p_record.visibility,
    'supersedesId',p_record.supersedes_id,'goalId',p_record.goal_id,
    'authorKind',p_record.author_kind,'createdAt',p_record.created_at,'updatedAt',p_record.updated_at
  );
$$;

revoke all on function private.eva_bussola_json(private.eva_bussola_records) from public, anon, authenticated, service_role;

create function private.eva_bussola_today()
returns date
language sql
stable
set search_path = ''
as $$
  select (now() at time zone 'America/Sao_Paulo')::date;
$$;

revoke all on function private.eva_bussola_today() from public, anon, authenticated, service_role;

-- Escapa curinga de ILIKE vindo da busca.
create function private.eva_bussola_like(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select '%' || replace(replace(replace(btrim(p_text),'\','\\'),'%','\%'),'_','\_') || '%';
$$;

revoke all on function private.eva_bussola_like(text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Leitura.
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; o sigilo é aplicado aqui.
create function public.eva_bussola_list(
  p_empresa uuid,
  p_kind text default null,
  p_status text default null,
  p_owner uuid default null,
  p_overdue boolean default false,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'operations');
  v_today date := private.eva_bussola_today();
  v_limit integer := least(greatest(coalesce(p_limit,100),1),200);
  v_offset integer := greatest(coalesce(p_offset,0),0);
  v_search text := nullif(btrim(coalesce(p_search,'')),'');
  v_total integer;
  v_items jsonb;
  v_counts jsonb;
begin
  with visible as (
    select r.* from private.eva_bussola_records r
    where r.empresa_id = p_empresa
      and private.eva_bussola_can_see(v_level,r.visibility)
  ), filtered as (
    select v.* from visible v
    where (p_kind is null or v.kind = p_kind)
      and (case when p_status is null then v.status in ('proposed','active') else v.status = p_status end)
      and (p_owner is null or v.owner_user_id = p_owner)
      and (not coalesce(p_overdue,false)
        or (v.kind = 'pending' and v.state <> 'done' and v.due_on < v_today))
      and (v_search is null
        or v.title ilike private.eva_bussola_like(v_search)
        or coalesce(v.body,'') ilike private.eva_bussola_like(v_search))
  ), page as (
    select f.* from filtered f
    order by (f.due_on is null), f.due_on, f.updated_at desc, f.id
    limit v_limit offset v_offset
  )
  select (select count(*)::integer from filtered),
    coalesce((select jsonb_agg(private.eva_bussola_json(p::private.eva_bussola_records)
      order by (p.due_on is null), p.due_on, p.updated_at desc, p.id) from page p),'[]'::jsonb),
    (select jsonb_build_object(
      'openPendencies',count(*) filter (where v.kind = 'pending' and v.status in ('proposed','active') and v.state <> 'done'),
      'overdue',count(*) filter (where v.kind = 'pending' and v.status in ('proposed','active') and v.state <> 'done' and v.due_on < v_today),
      'proposed',count(*) filter (where v.status = 'proposed'),
      'ideasToTriage',count(*) filter (where v.kind = 'idea' and v.state = 'new' and v.status = 'proposed'),
      'staleFacts',count(*) filter (where v.status = 'active' and v.review_on < v_today)
    ) from visible v)
  into v_total, v_items, v_counts;

  return jsonb_build_object('accessLevel',v_level,'total',v_total,'items',v_items,'counts',v_counts,
    'people',coalesce((select jsonb_agg(jsonb_build_object('id',m.user_id,'name',pr.name) order by pr.name)
      from public.crm_empresa_members m
      join public.profiles pr on pr.id = m.user_id
      where m.empresa_id = p_empresa and m.active and m.role = 'c_level'),'[]'::jsonb));
end;
$$;

revoke all on function public.eva_bussola_list(uuid,text,text,uuid,boolean,text,integer,integer) from public, anon;
grant execute on function public.eva_bussola_list(uuid,text,text,uuid,boolean,text,integer,integer) to authenticated;

-- Leitura para IA: só registro active, dentro do nível de quem autenticou a chamada.
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; o sigilo é aplicado aqui.
create function public.eva_bussola_ai_read(
  p_empresa uuid,
  p_kind text default null,
  p_search text default null,
  p_limit integer default 50
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'operations');
  v_today date := private.eva_bussola_today();
  v_limit integer := least(greatest(coalesce(p_limit,50),1),200);
  v_search text := nullif(btrim(coalesce(p_search,'')),'');
  v_items jsonb;
begin
  select coalesce(jsonb_agg(x.item order by x.updated_at desc),'[]'::jsonb) into v_items
  from (
    select r.updated_at, jsonb_build_object(
      'id',r.id,'kind',r.kind,'title',r.title,'body',r.body,'state',r.state,'source',r.source,
      'confirmedAt',r.confirmed_at,'reviewOn',r.review_on,'dueOn',r.due_on,
      'stale',coalesce(r.review_on < v_today,false)
    ) as item
    from private.eva_bussola_records r
    where r.empresa_id = p_empresa
      and r.status = 'active'
      and private.eva_bussola_can_see(v_level,r.visibility)
      and (p_kind is null or r.kind = p_kind)
      and (v_search is null
        or r.title ilike private.eva_bussola_like(v_search)
        or coalesce(r.body,'') ilike private.eva_bussola_like(v_search))
    order by r.updated_at desc
    limit v_limit
  ) x;

  return jsonb_build_object('accessLevel',v_level,'items',v_items);
end;
$$;

revoke all on function public.eva_bussola_ai_read(uuid,text,text,integer) from public, anon;
grant execute on function public.eva_bussola_ai_read(uuid,text,text,integer) to authenticated;

-- ---------------------------------------------------------------------------
-- Escrita. Só Diretoria; nível owner para o que é só do dono.
-- ---------------------------------------------------------------------------
-- Cria um registro como proposto. p_author_kind='ai' é o caminho da IA.
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; as regras são aplicadas aqui.
create function public.eva_bussola_create(
  p_empresa uuid,
  p_kind text,
  p_title text,
  p_body text default null,
  p_source text default null,
  p_visibility text default 'board',
  p_owner uuid default null,
  p_due_on date default null,
  p_review_on date default null,
  p_goal uuid default null,
  p_supersedes uuid default null,
  p_author_kind text default 'person'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'board');
  v_record private.eva_bussola_records;
begin
  if p_visibility = 'owner' and v_level <> 'owner' then
    raise exception 'BUSSOLA-403' using errcode = '42501';
  end if;
  if p_owner is not null and not coalesce(private.eva_is_member(p_empresa,p_owner),false) then
    raise exception 'BUSSOLA-OWNER-NOT-MEMBER' using errcode = '22023';
  end if;
  if p_supersedes is not null then
    perform private.eva_bussola_load(p_empresa,p_supersedes,v_level);
  end if;
  if p_goal is not null then
    perform private.eva_bussola_load(p_empresa,p_goal,v_level);
  end if;

  insert into private.eva_bussola_records(
    empresa_id,kind,title,body,status,state,source,visibility,owner_user_id,due_on,review_on,
    goal_id,supersedes_id,author_user_id,author_kind)
  values(
    p_empresa,p_kind,btrim(p_title),nullif(btrim(coalesce(p_body,'')),''),'proposed',
    case p_kind when 'pending' then 'open' when 'idea' then 'new' end,
    nullif(btrim(coalesce(p_source,'')),''),p_visibility,p_owner,p_due_on,p_review_on,
    p_goal,p_supersedes,auth.uid(),coalesce(p_author_kind,'person'))
  returning * into v_record;

  return private.eva_bussola_json(v_record);
end;
$$;

revoke all on function public.eva_bussola_create(uuid,text,text,text,text,text,uuid,date,date,uuid,uuid,text) from public, anon;
grant execute on function public.eva_bussola_create(uuid,text,text,text,text,text,uuid,date,date,uuid,uuid,text) to authenticated;

-- Pessoa confirma: proposed vira active. A IA não tem caminho para esta RPC como autora.
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; as regras são aplicadas aqui.
create function public.eva_bussola_confirm(
  p_empresa uuid,
  p_id uuid,
  p_source text default null,
  p_owner uuid default null,
  p_due_on date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'board');
  v_record private.eva_bussola_records := private.eva_bussola_load(p_empresa,p_id,v_level);
begin
  if v_record.status <> 'proposed' then
    raise exception 'BUSSOLA-NOT-PROPOSED' using errcode = '22023';
  end if;
  if p_owner is not null and not coalesce(private.eva_is_member(p_empresa,p_owner),false) then
    raise exception 'BUSSOLA-OWNER-NOT-MEMBER' using errcode = '22023';
  end if;

  update private.eva_bussola_records r
  set status = 'active',
      source = coalesce(nullif(btrim(coalesce(p_source,'')),''),r.source),
      owner_user_id = coalesce(p_owner,r.owner_user_id),
      due_on = coalesce(p_due_on,r.due_on),
      confirmed_by = auth.uid(),
      confirmed_at = now()
  where r.id = p_id
  returning * into v_record;

  return private.eva_bussola_json(v_record);
end;
$$;

revoke all on function public.eva_bussola_confirm(uuid,uuid,text,uuid,date) from public, anon;
grant execute on function public.eva_bussola_confirm(uuid,uuid,text,uuid,date) to authenticated;

-- Andamento de pendência.
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; as regras são aplicadas aqui.
create function public.eva_bussola_set_state(
  p_empresa uuid,
  p_id uuid,
  p_state text,
  p_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'board');
  v_record private.eva_bussola_records := private.eva_bussola_load(p_empresa,p_id,v_level);
begin
  if v_record.kind <> 'pending' then
    raise exception 'BUSSOLA-NOT-PENDING' using errcode = '22023';
  end if;

  update private.eva_bussola_records r
  set state = p_state, state_reason = nullif(btrim(coalesce(p_reason,'')),'')
  where r.id = p_id
  returning * into v_record;

  return private.eva_bussola_json(v_record);
end;
$$;

revoke all on function public.eva_bussola_set_state(uuid,uuid,text,text) from public, anon;
grant execute on function public.eva_bussola_set_state(uuid,uuid,text,text) to authenticated;

-- Triagem de ideia: as 5 perguntas são obrigatórias e a saída sempre traz o motivo.
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; as regras são aplicadas aqui.
create function public.eva_bussola_triage(
  p_empresa uuid,
  p_id uuid,
  p_decision text,
  p_reason text,
  p_answers jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'board');
  v_record private.eva_bussola_records := private.eva_bussola_load(p_empresa,p_id,v_level);
  v_key text;
begin
  if v_record.kind <> 'idea' then
    raise exception 'BUSSOLA-NOT-IDEA' using errcode = '22023';
  end if;
  if p_decision not in ('now','after_gate','no') or nullif(btrim(coalesce(p_reason,'')),'') is null then
    raise exception 'BUSSOLA-TRIAGE-INVALID' using errcode = '22023';
  end if;
  foreach v_key in array array['goal','gate','dependency','cost','whyNow'] loop
    if nullif(btrim(coalesce(p_answers->>v_key,'')),'') is null then
      raise exception 'BUSSOLA-TRIAGE-INCOMPLETE' using errcode = '22023';
    end if;
  end loop;

  update private.eva_bussola_records r
  set state = p_decision,
      state_reason = btrim(p_reason),
      triage = p_answers,
      status = 'active',
      confirmed_by = auth.uid(),
      confirmed_at = now()
  where r.id = p_id
  returning * into v_record;

  return private.eva_bussola_json(v_record);
end;
$$;

revoke all on function public.eva_bussola_triage(uuid,uuid,text,text,jsonb) from public, anon;
grant execute on function public.eva_bussola_triage(uuid,uuid,text,text,jsonb) to authenticated;

-- Arquiva sem apagar.
-- SECURITY DEFINER (justificativa): a tabela fica em private, sem grant; as regras são aplicadas aqui.
create function public.eva_bussola_archive(
  p_empresa uuid,
  p_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_level text := private.eva_bussola_require(p_empresa,'board');
  v_record private.eva_bussola_records := private.eva_bussola_load(p_empresa,p_id,v_level);
begin
  if nullif(btrim(coalesce(p_reason,'')),'') is null then
    raise exception 'BUSSOLA-REASON-REQUIRED' using errcode = '22023';
  end if;

  update private.eva_bussola_records r
  set status = 'archived', state_reason = btrim(p_reason)
  where r.id = p_id
  returning * into v_record;

  return private.eva_bussola_json(v_record);
end;
$$;

revoke all on function public.eva_bussola_archive(uuid,uuid,text) from public, anon;
grant execute on function public.eva_bussola_archive(uuid,uuid,text) to authenticated;

commit;
