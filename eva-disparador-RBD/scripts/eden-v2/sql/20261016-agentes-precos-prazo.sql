-- Éden v2, pacote A1 (decisões D5, D7, D8, D10, D11, D30 do Ederson, 15/10/2026).
-- Script REVISADO, NÃO executado. Rodar só depois de:
--   1) o PR #434 estar no main e a função process-message publicada
--      (antes disso o código antigo mostraria "de R$149,90 por R$99,90");
--   2) OK explícito do Ederson para esta escrita em produção.
-- Depois de rodar: salvar de novo cada agente na tela de configuração para recompilar o prompt.
--
-- O que muda (só 2 linhas de agent_clinic_config, agentes ativos com clínica ligada):
--   especialista: não assinante R$149,90 | assinante R$99,90   (era "de 149 por 99")
--   psicologia e nutrição: não assinante R$75,00 | assinante R$49,90   (era "de 99 por 49,90")
--   prazo de atendimento: 10 minutos (era 4)
-- Nota: original_price = não assinante, promo_price = assinante (ver _shared/clinic-pricing.ts).

begin;

-- Antes: conferir as linhas que serão alteradas.
select a.name, c.sla_minutes, c.pricing_rules
from public.agent_clinic_config c
join public.agents a on a.id = c.agent_id
where a.name in ('Agente 1 - Prospecção Outbound', 'Agente IA 2 - Vendas SPIN')
  and a.status = 'active'
  and c.enabled;

update public.agent_clinic_config c
set sla_minutes = 10,
    pricing_rules = '[
      {"label":"Consultas com especialista","original_price":149.9,"promo_price":99.9,"specialty_ids":[]},
      {"label":"Psicólogo e Nutricionista","original_price":75,"promo_price":49.9,"specialty_ids":[]}
    ]'::jsonb
from public.agents a
where a.id = c.agent_id
  and a.name in ('Agente 1 - Prospecção Outbound', 'Agente IA 2 - Vendas SPIN')
  and a.status = 'active'
  and c.enabled
returning a.name, c.sla_minutes, c.pricing_rules;

-- Esperado: exatamente 2 linhas. Se vier outro número, rodar "rollback;" em vez de "commit;".
commit;
