-- eva_chip_router_retoma_respostas_20261025: a resposta que ficou presa porque nenhum chip pôde
-- enviar volta para a fila quando um chip do grupo da empresa está saudável.
--
-- Plano "pool de chips" (Parte A, item 5): "Conversas presas num chip que caiu e têm resposta
-- pendente são retomadas pelo worker de recuperação." Hoje, com o roteador ligado, a
-- process-message tenta o chip da conversa e mais um do grupo; se os dois falham responde 503
-- e o process-message-worker tenta de novo em 30 s, 1, 2 e 4 min. Na 5ª falha o job fica
-- 'failed' para sempre: se os chips voltam 10 minutos depois, o cliente fica sem resposta.
--
-- Agora:
--   1. A process-message marca essa falha com error_code 'chip_unavailable' e o worker grava
--      o job com error_category 'process_message_chip_unavailable' (antes ia para o genérico
--      process_message_http_error). Muda no mesmo PR; sem ela nada é retomado.
--   2. public.eva_chip_router_revive_stuck_replies(limite) — só service_role, chamada pelo
--      process-message-worker antes de cada busca de jobs — devolve esses jobs para a fila
--      (attempt_count 4: mais uma tentativa, que passa pela troca de chip) quando:
--        * a flag 'eva.chips_roteador' está LIGADA para a empresa do chip (continua DESLIGADA);
--        * o job esgotou as 5 tentativas com essa falha há menos de 24 horas;
--        * a conversa continua ativa, sem pausa, e não chegou job mais novo dela;
--        * existe chip do grupo pronto para resposta (conectado, sem circuito aberto, em rampa
--          ou ativo e com cota de resposta);
--        * o job foi retomado menos de 3 vezes e não nos últimos 15 minutos.
--      A busca de jobs continua conferindo escopo de resposta, lista de bloqueio, opt-out e
--      pausa como hoje; a retomada só devolve a vez. Cada retomada fica em
--      private.eva_chip_router_job_revivals.
--
-- Com a flag desligada nada muda (nenhum job é tocado). Não toca provedor, segredo nem dados
-- além dos jobs retomados. As Edge Functions process-message e process-message-worker mudam
-- no mesmo PR e só chamam a RPC nova sem depender dela (falha é ignorada).

create table if not exists private.eva_chip_router_job_revivals (
  job_id uuid primary key references public.agent_message_jobs(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  revive_count integer not null default 1 check (revive_count between 1 and 3),
  first_revived_at timestamptz not null default now(),
  last_revived_at timestamptz not null default now()
);
create index if not exists eva_chip_router_job_revivals_empresa_idx
  on private.eva_chip_router_job_revivals (empresa_id, last_revived_at desc);
alter table private.eva_chip_router_job_revivals enable row level security;
drop policy if exists eva_chip_router_job_revivals_service on private.eva_chip_router_job_revivals;
create policy eva_chip_router_job_revivals_service on private.eva_chip_router_job_revivals
  for all to service_role using (true) with check (true);
revoke all on table private.eva_chip_router_job_revivals from public, anon, authenticated;
grant select, insert, update on table private.eva_chip_router_job_revivals to service_role;

-- Achar os jobs presos sem varrer a fila inteira.
create index if not exists agent_message_jobs_chip_unavailable_idx
  on public.agent_message_jobs (updated_at)
  where status = 'failed' and error_category = 'process_message_chip_unavailable';

create or replace function public.eva_chip_router_revive_stuck_replies(p_limit integer default 25)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 then
    raise exception 'invalid_limit' using errcode = '22023';
  end if;

  with stuck as (
    select job.id, assignment.empresa_id
      from public.agent_message_jobs job
      join public.device_empresa_assignments assignment
        on assignment.device_id = job.device_id and assignment.released_at is null
      join public.conversations conversation
        on conversation.id = job.conversation_id
       and conversation.status = 'active' and conversation.agent_paused = false
      left join private.eva_chip_router_job_revivals revival on revival.job_id = job.id
     where job.status = 'failed'
       and job.error_category = 'process_message_chip_unavailable'
       and job.attempt_count >= 5
       and job.updated_at > now() - interval '24 hours'
       and coalesce(revival.revive_count, 0) < 3
       and (revival.last_revived_at is null or revival.last_revived_at < now() - interval '15 minutes')
       and private.eva_chips_flag(assignment.empresa_id, 'eva.chips_roteador')
       and not exists (
         select 1 from public.agent_message_jobs newer
          where newer.conversation_id = job.conversation_id
            and newer.id <> job.id
            and newer.created_at > job.created_at)
       and exists (
         select 1 from private.eva_chip_router_candidates(assignment.empresa_id, 'reply', null, null) candidate)
     order by job.updated_at
     limit p_limit
       for update of job skip locked
  ), revived as (
    update public.agent_message_jobs job
       set attempt_count = 4,
           next_attempt_at = now(),
           updated_at = now()
      from stuck
     where job.id = stuck.id
    returning job.id, stuck.empresa_id
  ), recorded as (
    insert into private.eva_chip_router_job_revivals as r(job_id, empresa_id)
    select revived.id, revived.empresa_id from revived
    on conflict (job_id) do update set
      revive_count = r.revive_count + 1,
      last_revived_at = now()
    returning r.job_id
  )
  select count(*)::integer into v_count from recorded;
  return v_count;
end;
$$;
revoke all on function public.eva_chip_router_revive_stuck_replies(integer) from public, anon, authenticated;
grant execute on function public.eva_chip_router_revive_stuck_replies(integer) to service_role;
