-- Escopo receptivo contínuo respeita a validade (expires_at).
--
-- 20260915050000 criou o escopo 'fresh_inbound_continuous' com expires_at obrigatório (até
-- 366 dias), mas as quatro funções que decidem se a IA responde só olhavam expires_at do
-- escopo 'bounded'. Resultado: um escopo contínuo vencido continuava respondendo cliente
-- até alguém desligá-lo à mão. Agora o escopo vale até expires_at para as duas políticas;
-- para renovar, o C-Level usa eva_whatsapp_reply_scope_renew (que já aceita o contínuo).
--
-- Como em 20261023130300_eva_roteador_de_chips, as funções são alteradas a partir da
-- definição que está no banco (pg_get_functiondef), trocando só o trecho da validade. Isso
-- preserva a comparação de chip do roteador. Se o trecho esperado não existir, a migration
-- para com erro em vez de aplicar pela metade.
--
-- Não toca provedor, segredo, flag nem Edge Function. Nenhum escopo é desligado aqui: os
-- vencidos só deixam de autorizar resposta.

begin;

create or replace function pg_temp.eva_scope_expiry_patch(
  p_function regprocedure, p_pattern text, p_replacement text, p_expected integer)
returns void
language plpgsql
as $$
declare
  v_definition text := pg_get_functiondef(p_function);
  v_count integer := regexp_count(v_definition, p_pattern);
begin
  if v_count <> p_expected then
    raise exception 'eva_receptive_continuous_scope_expiry: % expected % match(es) of %, found %',
      p_function, p_expected, p_pattern, v_count;
  end if;
  execute regexp_replace(v_definition, p_pattern, p_replacement, 'g');
end;
$$;

-- Fila (lote e job exato) e reserva do envio: a validade vale para qualquer política; o
-- limite de tentativas continua só no escopo 'bounded'.
do $$
declare
  v_function regprocedure;
begin
  foreach v_function in array array[
    'public.claim_agent_message_job(uuid,uuid)'::regprocedure,
    'public.claim_agent_message_jobs(integer,uuid)'::regprocedure,
    'private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure]
  loop
    perform pg_temp.eva_scope_expiry_patch(v_function,
      '\(scope\.scope_policy\s*=\s*''fresh_inbound_continuous''\s+or\s+\(scope\.expires_at\s*>\s*now\(\)\s+and\s+scope\.used_attempts\s*<\s*scope\.max_attempts\)\)',
      'scope.expires_at > now() and (scope.scope_policy = ''fresh_inbound_continuous'' or scope.used_attempts < scope.max_attempts)',
      1);
  end loop;
end $$;

-- Exigência de entrega do texto receptivo contínuo: escopo vencido não exige nem autoriza.
select pg_temp.eva_scope_expiry_patch(
  'public.eva_receptive_text_continuous_delivery_required(uuid,uuid,uuid,uuid)'::regprocedure,
  'where\s+scope\.scope_policy\s*=\s*''fresh_inbound_continuous''\s+and\s+scope\.active\s+and\s+scope\.starts_at\s*<=\s*now\(\)',
  'where scope.scope_policy = ''fresh_inbound_continuous''
      and scope.active
      and scope.starts_at <= now()
      and scope.expires_at > now()',
  1);

-- create or replace preserva dono e GRANTs; reafirma o fechamento das funções públicas.
-- private.eva_reserve_whatsapp_agent_reply_scope fica com a ACL que tem: o wrapper público
-- (SECURITY INVOKER, só service_role) depende do EXECUTE padrão dela; quem a protege é o
-- schema private.
revoke all on function public.claim_agent_message_job(uuid, uuid) from public, anon, authenticated;
grant execute on function public.claim_agent_message_job(uuid, uuid) to service_role;
revoke all on function public.claim_agent_message_jobs(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_agent_message_jobs(integer, uuid) to service_role;
revoke all on function public.eva_receptive_text_continuous_delivery_required(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_receptive_text_continuous_delivery_required(uuid, uuid, uuid, uuid)
  to service_role;

notify pgrst, 'reload schema';
commit;
