-- Trem Vendas MVP (F1, 16/11/2026): a IA chega ao PIX pelo marcador
-- OPEN_PLAN_CHECKOUT:plan=<código>, que só abre ou continua o cadastro guiado do chat
-- (eva.whatsapp_cadastro_chat) com o plano já escolhido. O PIX sai pelo mesmo checkout do
-- portal (eva-patient-plan-checkout), com o valor de private.eva_patient_plan_offer_terms.
--
-- Flag nova, criada DESLIGADA (por empresa):
--   eva.venda_pix_chat   a Edge process-message ensina e trata o marcador OPEN_PLAN_CHECKOUT
-- Com a flag desligada nada muda: o marcador é ignorado e tirado do texto. Nenhum envio,
-- nenhuma cobrança, nenhum preço e nenhum dado pessoal novo. Migration só aditiva.
begin;

-- dono: Ederson (Diretoria da MobiMedical) liga e desliga, por empresa, depois da revisão humana.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.venda_pix_chat', false)
on conflict (flag_key) do nothing;

-- SECURITY DEFINER (justificativa): lê a flag por empresa em tabela private; só service_role
-- executa (a Edge process-message) e a função recusa outro papel. Devolve só um booleano.
create or replace function public.eva_whatsapp_chat_venda_pix(p_conversation_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_chat_denied' using errcode = '42501';
  end if;
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  return v_empresa is not null
     and private.eva_patient_plan_flag(v_empresa, 'eva.venda_pix_chat');
end $$;
revoke all on function public.eva_whatsapp_chat_venda_pix(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_venda_pix(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
