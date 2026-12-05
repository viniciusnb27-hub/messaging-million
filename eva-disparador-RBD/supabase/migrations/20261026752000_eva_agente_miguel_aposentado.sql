-- Decisão do dono (26/10, item 9): aposentar o agente "Miguel — Agente Financeiro da EVA"
-- (agent_key eva_finance_miguel). Há uma versão TESTED de 27/08 que nunca foi ativada nem
-- atende cliente. Ela não é apagada (a versão é imutável e o gatilho bloqueia DELETE): só
-- passa ao status RETIRED, que a constraint de lifecycle_status permite. O cartão de
-- registro sai da tela Agent Factory. Sem chamada de modelo, sem efeito para cliente.
update public.eva_agent_versions
   set lifecycle_status='RETIRED', updated_at=now()
 where agent_key='eva_finance_miguel'
   and lifecycle_status in ('DRAFT','TESTED')
   and customer_facing=false;
