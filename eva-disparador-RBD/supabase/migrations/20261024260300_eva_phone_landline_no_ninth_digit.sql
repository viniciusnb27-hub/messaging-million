-- Telefone fixo não ganha o nono dígito.
--
-- Várias funções normalizavam todo número brasileiro de 12 dígitos (55 + DDD + 8) inserindo
-- o 9 de celular. Para um fixo com WhatsApp Business (55 11 3333-4444) isso cria o celular
-- 55 11 9 3333-4444, que é de outra pessoa: campanha, opt-out e mensagens do GestorFlow
-- passavam a mirar um estranho. A regra certa (a mesma de private.eva_phone_br_canonical
-- e do canonicalPhone das Edges) é: o 9 entra só quando o número antigo de 8 dígitos começa
-- com 6–9 (faixa de celular); fixo (2–5) fica com 12 dígitos.
--
-- 1. private.eva_br_mobile_ninth_digit(text): insere o 9 só no celular antigo.
-- 2. Toda inserção "left(x, 4) || '9' || substr(x, 5)" nas funções abaixo passa a chamar o
--    helper. As funções são alteradas a partir da definição do banco (pg_get_functiondef);
--    se uma função existe e o trecho esperado não aparece, a migration para com erro.
-- 3. private.eva_canonical_whatsapp_destination aceita o fixo de 12 dígitos (antes ele
--    virava celular); private.eva_canonical_blast_contact_phone_strict deixa de inventar
--    celular a partir de fixo de 10 dígitos (passa a recusar, como já recusava 12).
--
-- Fixo continua sem resposta automática da IA (resolve_inbound_route e os escopos só aceitam
-- celular): a conversa vai para atendimento humano, no número certo.
-- Em produção há 0 supressões e 0 bloqueios de fixo, então nenhum hash gravado muda.
-- Não toca provedor, segredo, flag nem Edge Function.

begin;

create or replace function private.eva_br_mobile_ninth_digit(p_digits text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_digits ~ '^55[1-9][0-9][6-9][0-9]{7}$'
      then left(p_digits, 4) || '9' || substr(p_digits, 5)
    else p_digits
  end;
$$;
revoke all on function private.eva_br_mobile_ninth_digit(text) from public, anon, authenticated;
grant execute on function private.eva_br_mobile_ninth_digit(text) to service_role;

create or replace function pg_temp.eva_phone_patch(
  p_function text, p_pattern text, p_replacement text, p_flags text)
returns void
language plpgsql
as $$
declare
  v_function regprocedure := to_regprocedure(p_function);
  v_definition text;
  v_count integer;
begin
  if v_function is null then
    raise notice 'eva_phone_landline_no_ninth_digit: % não existe neste banco; pulado', p_function;
    return;
  end if;
  v_definition := pg_get_functiondef(v_function);
  v_count := regexp_count(v_definition, p_pattern, 1, p_flags);
  if v_count < 1 then
    -- Sem nenhuma inserção do 9 não há o que corrigir; com uma inserção num formato não
    -- reconhecido, para com erro em vez de deixar a regra antiga.
    if p_flags = 'i' and v_definition !~ '\|\|\s*''9''\s*\|\|' then
      raise notice 'eva_phone_landline_no_ninth_digit: % não insere o 9; pulado', p_function;
      return;
    end if;
    raise exception 'eva_phone_landline_no_ninth_digit: % sem o trecho esperado %', p_function, p_pattern;
  end if;
  execute regexp_replace(v_definition, p_pattern, p_replacement, 'g' || p_flags);
end;
$$;

-- 2. Inserção do nono dígito → helper (left/substr/substring, minúsculas ou maiúsculas).
do $$
declare
  v_function text;
  v_pattern text := '(?:left|substr|substring)\((regexp_replace\([^()]*\)|[a-z_][a-z0-9_.]*)'
    || '(?:,\s*1,\s*4|,\s*4|\s+from\s+1\s+for\s+4)\)\s*\|\|\s*''9''\s*\|\|\s*'
    || '(?:substr|substring)\((?:regexp_replace\([^()]*\)|[a-z_][a-z0-9_.]*)(?:,\s*5|\s+from\s+5)\)';
begin
  foreach v_function in array array[
    'public.claim_blast_contacts(uuid,integer,uuid)',
    'public.eva_record_inbound_optout(uuid,uuid,text,text,text,text)',
    'public.eva_reserve_authorized_whatsapp_dispatch(uuid,uuid,uuid,uuid,text,uuid)',
    'public.eva_warmup_observe_inbound(uuid,text)',
    'public.find_blast_agent_for_reply(uuid,text)',
    'private.eva_canonical_whatsapp_destination(text)',
    'private.materialize_blast_campaign_queue(uuid,jsonb,jsonb)',
    'private.sg_message_canonical_destination(text,text)',
    'public.resolve_inbound_route_legacy_v1(uuid,text)',
    'private.eva_distribution_recipient_eligible_internal(uuid,uuid,text)']
  loop
    perform pg_temp.eva_phone_patch(v_function, v_pattern,
      'private.eva_br_mobile_ninth_digit(\1)', 'i');
  end loop;
end $$;

-- 3a. Destino canônico de WhatsApp aceita o fixo de 12 dígitos.
select pg_temp.eva_phone_patch(
  'private.eva_canonical_whatsapp_destination(text)',
  'if\s+length\(v_digits\)\s*<>\s*13\s+or\s+left\(v_digits,\s*2\)\s*<>\s*''55''\s+then',
  'if not (length(v_digits) = 13 and left(v_digits, 2) = ''55'')
    and v_digits !~ ''^55[1-9][0-9][2-5][0-9]{7}$'' then',
  '');

-- 3b. O normalizador estrito (campanha e escopo da IA) só completa celular de 10 dígitos.
select pg_temp.eva_phone_patch(
  'private.eva_canonical_blast_contact_phone_strict(text)',
  'if\s+length\(v_digits\)\s*=\s*10\s+then',
  'if length(v_digits) = 10 and substring(v_digits from 3 for 1) between ''6'' and ''9'' then',
  '');

notify pgrst, 'reload schema';
commit;
