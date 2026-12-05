-- Prompt do SPIN: família de até 5 pessoas e empresa de 1 a 4 vidas fecham no portal.
--
-- Decisão do dono (23/10/2026, via sessão principal): a EVA vende sozinha; o
-- consultor só entra em cliente grande. O prompt do "Agente IA 2 - Vendas SPIN"
-- (6bffe308-48d7-45d6-84ab-883035fe3231, gravado por
-- scripts/eden-v2/sql/20261022-spin-receptivo-chip01.sql) ainda mandava transferir
-- toda família com mais de 3 pessoas. O portal já vende Familiar + 1 pessoa
-- (R$ 108,90, 4 pessoas) e Familiar + 2 pessoas (R$ 127,90, 5 pessoas), atrás da
-- flag eva.patient_plan_family_extra. Família de 6 ou mais e empresa de 5 vidas ou
-- mais continuam com o consultor.
--
-- Troca só os dois trechos exatos do prompt de 22/10. O prompt anterior fica no
-- eva_event_ledger (SPIN_PROMPT_REPLACED, previousPrompt) para desfazer. Banco sem
-- esse agente (CI, homologação) ou prompt já editado por outro caminho: só avisa
-- (NOTICE) e não grava nada, para não travar o release. Nenhum provedor é chamado.
begin;

do $$
declare
  v_agent public.agents;
  v_old_family constant text := '- Familiar: R$ 89,90 (3 pessoas). Cada pessoa adicional: R$ 19,00 por mês. Família com mais de 3 pessoas: explique o valor e transfira para um consultor fechar (emita TRANSFER_LEAD).';
  v_new_family constant text := '- Familiar: R$ 89,90 (3 pessoas).' || E'\n'
    || '- Familiar + 1 pessoa: R$ 108,90 (4 pessoas). Familiar + 2 pessoas: R$ 127,90 (5 pessoas). Cada pessoa adicional custa R$ 19,00 por mês e a família contrata sozinha no portal, como os outros planos.' || E'\n'
    || '- Família com 6 pessoas ou mais: explique que um consultor monta o plano e emita TRANSFER_LEAD.';
  v_old_transfer constant text := '- Empresa com 5 vidas ou mais, família com mais de 3 pessoas, faturado/boleto para empresa.';
  v_new_transfer constant text := '- Empresa com 5 vidas ou mais, família com 6 pessoas ou mais, faturado/boleto para empresa.';
  v_prompt text;
begin
  select * into v_agent from public.agents
   where id = '6bffe308-48d7-45d6-84ab-883035fe3231' and type = 'receptive'
   for update;
  if v_agent.id is null then
    raise notice 'spin_prompt_familia_portal: agente SPIN ausente, nada a fazer';
    return;
  end if;
  v_prompt := v_agent.prompt_compiled;
  if position(v_new_transfer in coalesce(v_prompt, '')) > 0 then
    raise notice 'spin_prompt_familia_portal: prompt já atualizado';
    return;
  end if;
  if (length(v_prompt) - length(replace(v_prompt, v_old_family, ''))) / length(v_old_family) <> 1
    or (length(v_prompt) - length(replace(v_prompt, v_old_transfer, ''))) / length(v_old_transfer) <> 1 then
    raise notice 'spin_prompt_familia_portal: prompt diferente do de 22/10, não alterado; ajuste pela tela do agente';
    return;
  end if;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (v_agent.empresa_id, 'agent', v_agent.id, 'SPIN_PROMPT_REPLACED',
    jsonb_build_object('previousPrompt', v_prompt, 'migration', '20261024200200',
      'reason', 'Dono 23/10/2026: família até 5 pessoas e empresa 1 a 4 vidas fecham no portal'));

  update public.agents
     set prompt_compiled = replace(replace(v_prompt, v_old_family, v_new_family), v_old_transfer, v_new_transfer),
         updated_at = now()
   where id = v_agent.id;
end $$;

commit;
