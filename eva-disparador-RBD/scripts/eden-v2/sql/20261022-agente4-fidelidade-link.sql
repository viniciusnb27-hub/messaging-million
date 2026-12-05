-- Agente 4 (Outbound B2C MEI): discurso alinhado aos Termos e às regras do dono, e link
-- assinado do portal. Subtarefa 2 "MobiMedical pronta para vender", 22/10/2026.
-- Script REVISADO, NÃO executado. Rodar só:
--   1) depois do PR "Agente 4 manda o link assinado do portal" estar no main, com a migration
--      20261023110100 aplicada e o process-message publicado (escopo eva_venda_mobimedical_20261022);
--   2) com OK explícito do Ederson para esta escrita em produção.
-- Rodar no SQL Editor de produção, um bloco por vez. Cada bloco confere tudo antes e PARA
-- (raise exception) se algo não bater; nada é gravado nesse caso. Cada bloco tem o DESFAZER.
--
-- Bloco A: troca a linha "Sem fidelidade" do prompt pela regra dos Termos de Uso (12 meses,
--          multa de 30% sobre as mensalidades que faltam) e acrescenta as regras comerciais do
--          dono (sem adesão, pré-pago, faturado só com contrato autorizado pela diretoria,
--          Duplo R$ 59,90, primeira consulta grátis). Arrependimento de 7 dias (art. 49 do CDC,
--          como nos Termos): a IA só fala dele se o cliente perguntar.
-- Bloco B: liga a configuração de clínica do Agente 4 (agent_clinic_config.enabled). Sem ela
--          o process-message não ensina o marcador do link assinado. Os efeitos legados de
--          clínica (criar conta, agendar) seguem desligados no código
--          (LEGACY_CLINIC_PROVIDER_EFFECTS = false).

-- =====================================================================
-- A) Prompt do Agente 4
-- =====================================================================
do $$
declare
  v_agent constant uuid := '4fa09542-792d-4e64-b337-8ecd07d775e5';
  -- Linha conferida em produção em 18/10/2026 (sessão pente-fino-whatsapp).
  v_old constant text := '- Sem fidelidade: cancela quando quiser e usa até o fim do mês pago. Desistindo em até 7 dias da compra, recebe o valor de volta (direito de arrependimento).';
  v_new constant text := '- Fidelidade de 12 meses: se cancelar antes, paga multa de 30% sobre as mensalidades que faltam (exemplo: cancelando no 5º mês, faltam 7 meses e a multa é 30% de 7 mensalidades). O portal mostra o valor exato antes de confirmar. Se perguntarem sobre desistência: pessoa física pode desistir em até 7 dias da ativação, sem multa, como dizem os Termos de Uso do portal; fale disso só se perguntarem.';
  v_rules constant text := E'\n\nREGRAS COMERCIAIS (dono, 22/10/2026):\n'
    || E'- Não existe taxa de adesão. Nunca fale em adesão.\n'
    || E'- O plano é pré-pago: a pessoa paga a mensalidade no portal (PIX) e o plano é ativado quando o pagamento é confirmado.\n'
    || E'- Faturado ou pós-pago não é oferecido para pessoa física nem MEI. Só existe para empresa com contrato autorizado pela diretoria: nesse caso, transfira para o consultor.\n'
    || E'- O plano Duplo (2 vidas) custa R$ 59,90 por mês.\n'
    || E'- A primeira consulta é grátis, antes de contratar. Ofereça a consulta grátis primeiro.\n'
    || E'- Para cadastro, consulta grátis ou contratação, mande o link oficial do portal (o sistema gera um link seguro). Nunca peça CPF, senha ou pagamento pelo WhatsApp.';
  v_prompt text;
  v_rows integer;
begin
  select prompt_compiled into v_prompt
  from public.agents
  where id = v_agent and name = 'Agente 4 - Outbound B2C MEI'
  for update;
  if v_prompt is null then raise exception 'PARE: Agente 4 não encontrado'; end if;
  if position('REGRAS COMERCIAIS (dono, 22/10/2026)' in v_prompt) > 0 then
    raise exception 'PARE: este bloco já foi aplicado';
  end if;
  if (select count(*) from regexp_matches(v_prompt, 'Sem fidelidade', 'gi')) <> 1
     or position(v_old in v_prompt) = 0 then
    raise exception 'PARE: a linha "Sem fidelidade" mudou desde 18/10; confira o prompt antes de trocar';
  end if;

  update public.agents
  set prompt_compiled = replace(prompt_compiled, v_old, v_new) || v_rules, updated_at = now()
  where id = v_agent;
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then raise exception 'PARE: UPDATE afetou % linhas', v_rows; end if;

  select prompt_compiled into v_prompt from public.agents where id = v_agent;
  if position('Sem fidelidade' in v_prompt) > 0 or position(v_new in v_prompt) = 0
     or position('REGRAS COMERCIAIS (dono, 22/10/2026)' in v_prompt) = 0 then
    raise exception 'PARE: conferência depois da troca falhou';
  end if;
  raise notice 'OK: Agente 4 fala fidelidade de 12 meses + multa de 30%% e as regras comerciais.';
end $$;

-- Conferir (fora do bloco): n_sem = 0, n_fid = 1, regras = 1.
-- Leia também as linhas de alerta: devem vir vazias (nada de adesão, teste de 7 dias ou
-- devolução prometida). Se vier algo, mostre ao Ederson antes de seguir.
select (select count(*) from regexp_matches(prompt_compiled, 'Sem fidelidade', 'gi')) n_sem,
       (select count(*) from regexp_matches(prompt_compiled, 'Fidelidade de 12 meses', 'g')) n_fid,
       (select count(*) from regexp_matches(prompt_compiled, 'REGRAS COMERCIAIS \(dono, 22/10/2026\)', 'g')) regras,
       array(select m[1] from regexp_matches(prompt_compiled,
         '([^\n]*(taxa de ades|teste de 7 dias|teste gr[aá]tis de 7|devolu|arrependimento)[^\n]*)', 'gi') m) alertas
from public.agents where id = '4fa09542-792d-4e64-b337-8ecd07d775e5';

-- DESFAZER A (volta exatamente ao prompt de antes):
-- do $$
-- declare
--   v_agent constant uuid := '4fa09542-792d-4e64-b337-8ecd07d775e5';
--   v_old constant text := '- Sem fidelidade: cancela quando quiser e usa até o fim do mês pago. Desistindo em até 7 dias da compra, recebe o valor de volta (direito de arrependimento).';
--   v_new constant text := '- Fidelidade de 12 meses: se cancelar antes, paga multa de 30% sobre as mensalidades que faltam (exemplo: cancelando no 5º mês, faltam 7 meses e a multa é 30% de 7 mensalidades). O portal mostra o valor exato antes de confirmar. Se perguntarem sobre desistência: pessoa física pode desistir em até 7 dias da ativação, sem multa, como dizem os Termos de Uso do portal; fale disso só se perguntarem.';
--   v_rows integer;
-- begin
--   update public.agents
--   set prompt_compiled = replace(
--         left(prompt_compiled, position(E'\n\nREGRAS COMERCIAIS (dono, 22/10/2026):' in prompt_compiled) - 1),
--         v_new, v_old),
--       updated_at = now()
--   where id = v_agent and position(E'\n\nREGRAS COMERCIAIS (dono, 22/10/2026):' in prompt_compiled) > 0;
--   get diagnostics v_rows = row_count;
--   if v_rows <> 1 then raise exception 'PARE: DESFAZER afetou % linhas', v_rows; end if;
-- end $$;

-- =====================================================================
-- B) Configuração de clínica do Agente 4 (para o link assinado do portal)
-- =====================================================================
do $$
declare
  v_agent constant uuid := '4fa09542-792d-4e64-b337-8ecd07d775e5';
  v_rows integer;
begin
  if not exists (select 1 from public.agents
                 where id = v_agent and name = 'Agente 4 - Outbound B2C MEI'
                   and type = 'prospecting' and status = 'active') then
    raise exception 'PARE: Agente 4 não está ativo como agente de prospecção';
  end if;
  if exists (select 1 from public.agent_clinic_config where agent_id = v_agent and enabled) then
    raise exception 'PARE: a configuração de clínica do Agente 4 já está ligada';
  end if;

  insert into public.agent_clinic_config (agent_id, enabled)
  values (v_agent, true)
  on conflict (agent_id) do update set enabled = true, updated_at = now();
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then raise exception 'PARE: gravação afetou % linhas', v_rows; end if;
  raise notice 'OK: Agente 4 pode mandar o link assinado do portal.';
end $$;

-- Conferir: enabled = true; os efeitos legados ficam desligados mesmo com estes campos.
select agent_id, enabled, scheduling_enabled, pronto_atendimento_enabled, magic_link_enabled, free_trial_enabled
from public.agent_clinic_config where agent_id = '4fa09542-792d-4e64-b337-8ecd07d775e5';

-- DESFAZER B:
-- update public.agent_clinic_config set enabled = false, updated_at = now()
-- where agent_id = '4fa09542-792d-4e64-b337-8ecd07d775e5';
