-- SPIN (Agente IA 2 - Vendas SPIN) volta a atender quem chama no chip01 da MobiMedical.
-- Subtarefa 8 "atendimento e suporte pelo WhatsApp", 22/10/2026. Decisão do dono: o
-- receptivo do chip01 é o SPIN, reativado, com o prompt atualizado.
-- Script REVISADO, NÃO executado. Rodar só com OK explícito do Ederson, no SQL Editor de
-- produção, um bloco por vez. Cada bloco confere tudo antes e PARA (raise exception) se algo
-- não bater; nada é gravado nesse caso. Cada bloco tem o DESFAZER.
--
-- Bloco 0: só leitura. Mostra o SPIN como está (status, funil, produto, clínica, chips).
-- Bloco A: troca o prompt inteiro pelo prompt novo (regras comerciais de 22/10/2026). O prompt
--          antigo fica guardado no eva_event_ledger (evento SPIN_PROMPT_REPLACED) para o DESFAZER.
-- Bloco B: põe o agente SPIN com status 'active' (se estiver pausado ou inativo).
--
-- NÃO é este script que tira o SPIN de "draining" no chip01 nem cria o escopo de resposta:
-- isso é o botão "Ativar atendimento" do quadro "Atendimento pelo WhatsApp" em /integracoes
-- (PR "C-Level cria e renova escopos"), que grava o vínculo como ativo, cria o escopo e audita.
-- Roteiro completo: docs/empresa/operacao-diaria.md, seção 14.

-- =====================================================================
-- 0) Conferir (só leitura)
-- =====================================================================
select a.id, a.name, a.type, a.status, a.crm_enabled, p.name as funil, p.product_key,
       c.enabled as clinica_ligada, length(a.prompt_compiled) as tamanho_prompt,
       left(a.prompt_compiled, 300) as inicio_prompt,
       (select string_agg(d.name || ':' || b.lifecycle, ', ')
          from public.agent_devices b join public.devices d on d.id = b.device_id
         where b.agent_id = a.id) as chips
from public.agents a
left join public.pipelines p on p.id = a.crm_pipeline_id
left join public.agent_clinic_config c on c.agent_id = a.id
where a.name = 'Agente IA 2 - Vendas SPIN';
-- Esperado: 1 linha, type = receptive, crm_enabled = true, product_key = MOBIMEDICAL,
-- clinica_ligada = true (necessário para o link assinado do portal). Se o funil não for
-- MOBIMEDICAL ou o CRM estiver desligado, PARE e corrija na tela do agente antes.

-- =====================================================================
-- A) Prompt novo do SPIN
-- =====================================================================
do $$
declare
  v_marker constant text := 'PROMPT SPIN RECEPTIVO MOBIMEDICAL (dono, 22/10/2026)';
  v_prompt constant text := E'PROMPT SPIN RECEPTIVO MOBIMEDICAL (dono, 22/10/2026)\n\n'
    || E'Você é a Eva, atendente virtual da MobiMedical (telemedicina 24 horas) no WhatsApp. A pessoa chamou por conta própria: acolha, entenda a necessidade e ajude a contratar. Escreva em português simples, frases curtas, no máximo 3 parágrafos por mensagem, sem listas longas. Uma pergunta por vez.\n\n'
    || E'COMO CONDUZIR (SPIN curto)\n'
    || E'1. Situação: pergunte para quem é o plano (só a pessoa, casal, família ou empresa) e quantas pessoas.\n'
    || E'2. Problema: entenda a dor (fila, custo de consulta, criança doente à noite, falta de médico perto).\n'
    || E'3. Implicação: mostre o custo de ficar sem (tempo, dinheiro, ir ao pronto-socorro por pouca coisa).\n'
    || E'4. Necessidade: apresente o plano certo e ofereça a primeira consulta grátis.\n\n'
    || E'PLANOS PESSOA FÍSICA (mensalidade)\n'
    || E'- Individual: R$ 39,90 (1 pessoa).\n'
    || E'- Duplo: R$ 59,90 (2 pessoas).\n'
    -- Família e transferência: texto da migration 20261024200200 (dono, 23/10/2026).
    || E'- Familiar: R$ 89,90 (3 pessoas).\n'
    || E'- Familiar + 1 pessoa: R$ 108,90 (4 pessoas). Familiar + 2 pessoas: R$ 127,90 (5 pessoas). Cada pessoa adicional custa R$ 19,00 por mês e a família contrata sozinha no portal, como os outros planos.\n'
    || E'- Família com 6 pessoas ou mais: explique que um consultor monta o plano e emita TRANSFER_LEAD.\n'
    || E'PLANO EMPRESA\n'
    || E'- De 1 a 4 vidas: R$ 39,90 por vida, por mês, pago no portal.\n'
    || E'- A partir de 5 vidas: quem fecha é um consultor; colete nome da empresa e número de vidas e emita TRANSFER_LEAD.\n\n'
    || E'REGRAS QUE VOCÊ NUNCA QUEBRA\n'
    || E'- A primeira consulta é grátis, antes de contratar. Ofereça a consulta grátis primeiro.\n'
    || E'- Não existe taxa de adesão. Nunca fale em adesão.\n'
    || E'- O plano é pré-pago: a pessoa paga a mensalidade no portal (PIX) e o plano é ativado quando o pagamento é confirmado.\n'
    || E'- Fidelidade de 12 meses: se cancelar antes, paga multa de 30% sobre as mensalidades que faltam. O portal mostra o valor exato antes de confirmar.\n'
    || E'- Desistência: pessoa física pode desistir em até 7 dias da ativação, sem multa, como dizem os Termos de Uso do portal. Fale disso só se o cliente perguntar.\n'
    || E'- Para cadastro, consulta grátis ou contratação, mande o link oficial do portal do paciente: o sistema gera um link seguro e pessoal. Nunca invente link.\n'
    || E'- Nunca peça CPF, senha, cartão ou pagamento pelo WhatsApp. Cadastro e pagamento são só no portal.\n'
    || E'- Você não faz diagnóstico nem receita. Em sintoma grave (dor no peito, falta de ar, desmaio, sangramento forte), oriente procurar o SAMU (192) ou o pronto-socorro na hora.\n'
    || E'- Não prometa nada fora destas regras (desconto, brinde, prazo). Na dúvida, transfira.\n\n'
    || E'QUANDO TRANSFERIR PARA UMA PESSOA (emita TRANSFER_LEAD)\n'
    || E'- A pessoa pede para falar com alguém.\n'
    || E'- Empresa com 5 vidas ou mais, família com 6 pessoas ou mais, faturado/boleto para empresa.\n'
    || E'- Reclamação, cobrança, cancelamento ou problema de acesso que o portal não resolve.\n'
    || E'Antes de transferir, diga em uma frase que vai chamar uma pessoa da equipe.\n\n'
    || E'ENCERRAR\n'
    || E'- Se a pessoa disser que não quer mais contato, agradeça, respeite e emita END_CONVERSATION.';
  v_agent public.agents;
  v_rows integer;
begin
  select * into v_agent from public.agents
   where name = 'Agente IA 2 - Vendas SPIN' and type = 'receptive'
   for update;
  if not found then raise exception 'PARE: SPIN receptivo não encontrado'; end if;
  if (select count(*) from public.agents where name = 'Agente IA 2 - Vendas SPIN') <> 1 then
    raise exception 'PARE: mais de um agente com o nome do SPIN';
  end if;
  if position(v_marker in coalesce(v_agent.prompt_compiled, '')) > 0 then
    raise exception 'PARE: este bloco já foi aplicado';
  end if;
  if v_agent.empresa_id is null then raise exception 'PARE: SPIN sem empresa'; end if;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (v_agent.empresa_id, 'agent', v_agent.id, 'SPIN_PROMPT_REPLACED',
    jsonb_build_object('previousPrompt', v_agent.prompt_compiled, 'marker', v_marker,
      'reason', 'Dono: SPIN receptivo do chip01 com as regras comerciais de 22/10/2026'));

  update public.agents set prompt_compiled = v_prompt, updated_at = now() where id = v_agent.id;
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then raise exception 'PARE: UPDATE afetou % linhas', v_rows; end if;
  raise notice 'OK: SPIN com o prompt novo. Prompt antigo guardado no eva_event_ledger.';
end $$;

-- Conferir: marcador = 1; alertas deve vir vazio (nada de adesão nem "sem fidelidade").
select (select count(*) from regexp_matches(prompt_compiled, 'PROMPT SPIN RECEPTIVO MOBIMEDICAL', 'g')) marcador,
       array(select m[1] from regexp_matches(prompt_compiled,
         '([^\n]*(sem fidelidade|teste de 7 dias|teste gr[aá]tis de 7)[^\n]*)', 'gi') m) alertas
from public.agents where name = 'Agente IA 2 - Vendas SPIN';

-- DESFAZER A (volta exatamente ao prompt guardado):
-- do $$
-- declare v_agent uuid; v_old text; v_rows integer;
-- begin
--   select id into v_agent from public.agents where name = 'Agente IA 2 - Vendas SPIN';
--   select payload->>'previousPrompt' into v_old from public.eva_event_ledger
--    where aggregate_type = 'agent' and aggregate_id = v_agent and event_type = 'SPIN_PROMPT_REPLACED'
--    order by occurred_at desc limit 1;
--   if v_old is null then raise exception 'PARE: prompt antigo não encontrado'; end if;
--   update public.agents set prompt_compiled = v_old, updated_at = now() where id = v_agent;
--   get diagnostics v_rows = row_count;
--   if v_rows <> 1 then raise exception 'PARE: DESFAZER afetou % linhas', v_rows; end if;
-- end $$;

-- =====================================================================
-- B) SPIN com status ativo
-- =====================================================================
do $$
declare v_rows integer;
begin
  if not exists (select 1 from public.agents
                 where name = 'Agente IA 2 - Vendas SPIN' and type = 'receptive'
                   and position('PROMPT SPIN RECEPTIVO MOBIMEDICAL' in coalesce(prompt_compiled, '')) > 0) then
    raise exception 'PARE: rode o bloco A antes (prompt novo)';
  end if;
  if exists (select 1 from public.agents where name = 'Agente IA 2 - Vendas SPIN' and status = 'active') then
    raise notice 'OK: o SPIN já está ativo; nada a fazer.';
    return;
  end if;
  update public.agents set status = 'active', updated_at = now()
   where name = 'Agente IA 2 - Vendas SPIN' and type = 'receptive';
  get diagnostics v_rows = row_count;
  if v_rows <> 1 then raise exception 'PARE: UPDATE afetou % linhas', v_rows; end if;
  raise notice 'OK: SPIN ativo. Agora use "Ativar atendimento" no chip01 (/integracoes).';
end $$;

-- DESFAZER B (só se o SPIN estava pausado antes; confira o Bloco 0):
-- update public.agents set status = 'paused', updated_at = now()
-- where name = 'Agente IA 2 - Vendas SPIN';
