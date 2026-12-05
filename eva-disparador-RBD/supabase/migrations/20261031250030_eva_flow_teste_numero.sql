-- Flow: "Testar no meu WhatsApp" (flag eva.flow_teste_numero, nasce DESLIGADA).
-- Duas RPCs de LEITURA sobre a lista de destinos de teste da faixa transacional
-- (private.eva_whatsapp_transactional_test_destinations). Nada é gravado aqui e nada é enviado:
-- o envio do teste é da edge eva-flow-test, que só manda para número desta lista.
begin;

-- dono: a Diretoria liga eva.flow_teste_numero por empresa, depois de cadastrar o número de teste.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.flow_teste_numero', false)
on conflict (flag_key) do nothing;

-- Quantos destinos de teste valem agora (sem expirar), para a tela ligar ou desligar o botão.
-- SECURITY DEFINER (justificativa): lê tabela private sem GRANT à API; só a Diretoria da empresa
-- passa (42501) e a resposta não traz número nem hash, só a contagem e os rótulos.
create or replace function public.eva_flow_test_targets(p_empresa uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_n integer;
  v_labels jsonb;
begin
  if auth.role() is distinct from 'service_role'
     and not private.eva_flow_is_diretoria(p_empresa, auth.uid()) then
    raise exception 'flow_access_denied' using errcode = '42501';
  end if;
  select count(*)::integer,
         coalesce(jsonb_agg(coalesce(d.label, 'Número de teste') order by d.created_at), '[]'::jsonb)
    into v_n, v_labels
    from private.eva_whatsapp_transactional_test_destinations d
   where d.empresa_id = p_empresa and d.expires_at > pg_catalog.now();
  return jsonb_build_object('destinos', v_n, 'rotulos', v_labels, 'externalEffects', false);
end
$fn$;
revoke all on function public.eva_flow_test_targets(uuid) from public, anon;
grant execute on function public.eva_flow_test_targets(uuid) to authenticated, service_role;

-- O número está na lista de destinos de teste da empresa, dentro da validade? Só o service_role
-- (a edge eva-flow-test) chama; é a trava que vale ANTES de qualquer envio de teste.
-- SECURITY DEFINER (justificativa): compara o hash com tabela private; sem GRANT a authenticated.
create or replace function public.eva_flow_test_destination_ok(p_empresa uuid, p_destination text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_digits text := pg_catalog.regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_hash text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'flow_test_denied' using errcode = '42501';
  end if;
  if p_empresa is null or pg_catalog.char_length(v_digits) < 10 or pg_catalog.char_length(v_digits) > 15 then
    return false;
  end if;
  v_hash := private.eva_whatsapp_destination_hash(v_digits);
  if v_hash is null then return false; end if;
  return exists (
    select 1 from private.eva_whatsapp_transactional_test_destinations d
     where d.empresa_id = p_empresa and d.destination_hash = v_hash
       and d.expires_at > pg_catalog.now());
end
$fn$;
revoke all on function public.eva_flow_test_destination_ok(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_flow_test_destination_ok(uuid, text) to service_role;

commit;
