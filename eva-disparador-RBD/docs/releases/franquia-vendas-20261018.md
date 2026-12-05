# Franquia pronta para vender — release `eva_franquia_vendas_20261018`

Migration `20261019130200_eva_revenda_team_leads_share_statement.sql` + aplicação. Sem Edge Function.
Nada aqui credita, fecha ou paga participação ou comissão: a EVA só calcula e mostra. O repasse da
franquia continua travado (20261015065849), e a franquia paga os vendedores fora da EVA.

## O que muda para cada pessoa

| Quem                         | Depois                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| EVA (IA)                     | Atende todo lead e fecha sozinha o que conseguir. Quando não consegue (5+ vidas, cliente pede pessoa, impasse), passa o lead em **rodízio em dois níveis**: primeiro alterna entre as franquias liberadas para vender, depois entre os vendedores ativos (CLT e MEI) da franquia escolhida, com quem está marcado como disponível na frente. Hoje só a Juliana existe, então tudo vai para a equipe dela. Sem franquia liberada, vale a distribuição da própria empresa, como hoje. O lead fica marcado como da franquia. |
| Dono (Gestão → Revendas)     | Cria a revenda (a fila vem junto), **adiciona vendedor** já cadastrado como CLT ou MEI e libera as vendas.                                                                                                                                                                                                                                                                                                                                                                                                                |
| Franqueada (/franquia)       | **Equipe**: adiciona vendedor já cadastrado (CLT/MEI), desativa e reativa vendedores, define a meta do mês do CLT e vê os números do mês. **Leads**: filtro por vendedor e "Passar para…". **Comissão**: prévia dos 30% e **quanto a franquia deve a cada vendedor**. **Financeiro**: extrato dos 30% por pagamento, com "Repasse pausado".                                                                                                                                                                               |
| Vendedor da franquia         | Vê os leads da franquia em aberto e os dele. O lead que ele cadastra entra na fila da franquia. Monta a proposta; o cliente aceita e paga no portal. Vê a própria comissão em "Minhas vendas" (tela do vendedor).                                                                                                                                                                                                                                                                                                         |
| Outros vendedores da empresa | Continuam sem ver os leads da franquia. Deixam de receber transferência da IA enquanto houver franquia liberada com vendedor ativo.                                                                                                                                                                                                                                                                                                                                                                                       |

### Contas

- **Participação da franquia** (a Yatta paga): 30% × (recebido − recebido × imposto de referência − vidas × custo LSX de referência).
  - As vidas vêm do contrato ou da proposta aceita. Se faltarem, a EVA usa as vidas do plano vendido.
  - Se nada disso existir, a linha fica "Sem nº de vidas" e não entra na prévia.
- **Comissão do vendedor** (a franquia paga): 1 mensalidade do plano vendido, só quando a venda é paga.
  - Ela é paga em 3 parcelas mensais, a partir do mês do 1º pagamento. Exemplo: um plano de R$ 150 gera 3 parcelas de R$ 50.
  - Plano anual pago à vista: parcela única, no valor de 1 mensalidade (valor anual ÷ 12).
  - Venda cancelada: as parcelas do mês do cancelamento em diante são canceladas.
  - **MEI**: recebe em toda venda paga.
  - **CLT**: recebe só sobre o valor vendido no mês **acima da meta**. Exemplo: com meta de R$ 5.000 e vendas de R$ 3.990, R$ 5.990 e R$ 3.990, a 1ª venda não gera comissão, a 2ª gera R$ 4.980 (o que passou da meta) e a 3ª gera R$ 3.990.
  - CLT sem meta no mês, ou vendedor sem tipo definido: comissão zero, com aviso na tela.

## O que NÃO faz (fica para depois)

- A franqueada **criar a conta** de um vendedor novo. Hoje o dono cria em Usuários (área de login, pede revisão própria) e depois a franqueada inclui a pessoa na equipe.
- Pagar vendedor ou franquia: fora da EVA.
- Repasse, carteira e fechamento do mês da franquia: continuam travados até conciliar NF e custo LSX.

## Riscos

1. **Isolamento de franquia (revisão humana)**: a regra que esconde os leads da franquia agora também deixa passar o vendedor **ativo da equipe e da fila** da própria franquia. Vendedor de fora continua bloqueado (teste pgTAP).
2. **Transferência da IA (revisão humana)**: a função `create_crm_lead_for_transfer` foi **embrulhada**. A original, cujo corpo em prod difere do repositório, foi renomeada para `create_crm_lead_for_transfer_pipeline_rr`. Ela continua rodando primeiro, e depois o lead **novo** passa para o próximo vendedor de franquia.
   - Se a original já tiver avisado o vendedor do funil, esse aviso pode ter ido para ele. A atribuição final é a da franquia.
   - A migration **falha na Execução A** se a assinatura em prod não for a esperada `(_conversation_id uuid) returns crm_leads`.
3. **Lead cadastrado pelo vendedor da franquia** vira da franquia. Lead criado pelo servidor (integrações) não muda.
4. **Comissão e participação** são cálculos de leitura: nada é lançado. A fórmula congelada dos 30% não mudou; só ganhou a busca das vidas.

## Como publicar (só a sessão principal, com pedido do dono)

- Execução A: `release_sha=<SHA do main>`, `edge_manifest=eva_franquia_vendas_20261018`, `preview_migrations=true`, o resto `false`.
- Execução B: mesmo SHA e manifest, com `apply_migrations=true` e `deploy_application=true`, o resto `false`.

---

## Script de dados da Franquia — Juliana (o dono roda no SQL Editor, depois da Execução B)

**Antes**, rode as consultas do diagnóstico, que só leem dados. O script abaixo **altera dados**. Leia cada passo.
Tudo roda numa transação. Se algum `raise` disparar, nada é gravado.

### Antes de rodar

1. Em Usuários, confira se **Angélica, Ingrid e Marcos** têm conta com o papel **Vendedor** e estão na empresa
   MobiMedical. Quem não tiver conta, crie antes.
2. Preencha os **e-mails** deles no bloco marcado `<<<`. Para a Angélica, preencha também se é **CLT ou MEI**.
   Ingrid e Marcos já estão como **MEI**, como o dono informou.
3. A Juliana entra na equipe para receber leads da EVA no rodízio. Ela fica como MEI. Se ela não deve ter
   comissão própria, troque para `null` e a tela vai avisar "tipo não definido".
4. **Fila padrão (decisão do dono: separar).** A fila da equipe da Juliana era a fila de entrada padrão da empresa.
   O script tira dela esse papel: lead de formulário ou integração sem vendedor volta a ser da empresa, e cada
   franquia fica só com a própria fila.

```sql
begin;

do $$
declare
  v_sellers jsonb := jsonb_build_array(            -- <<< e-mails e contratação
    jsonb_build_object('email', 'EMAIL-DA-ANGELICA', 'type', 'MEI'),  -- <<< CLT ou MEI
    jsonb_build_object('email', 'EMAIL-DA-INGRID',   'type', 'MEI'),
    jsonb_build_object('email', 'EMAIL-DO-MARCOS',   'type', 'MEI')
  );
  v_juliana_type text := 'MEI';                     -- <<< 'MEI', 'CLT' ou null
  v_unit private.eva_business_units;
  v_count integer;
  v_team uuid;
  v_item jsonb;
  v_user uuid;
begin
  -- 1) Exatamente uma unidade com o id que começa por 2d882f4d.
  select count(*) into v_count from private.eva_business_units where id::text like '2d882f4d%';
  if v_count <> 1 then raise exception 'esperava 1 unidade 2d882f4d, achei %', v_count; end if;
  select * into v_unit from private.eva_business_units where id::text like '2d882f4d%' for update;

  if not v_unit.active then raise exception 'a unidade da Juliana está inativa'; end if;
  if v_unit.unit_type <> 'franchise_external' then
    raise exception 'tipo inesperado: % (esperado franchise_external)', v_unit.unit_type;
  end if;
  if v_unit.franchise_owner_user_id is null or not exists(
      select 1 from public.user_roles r
       where r.user_id = v_unit.franchise_owner_user_id and r.role::text = 'franchise_manager') then
    raise exception 'a dona da unidade não tem o papel franchise_manager';
  end if;

  -- 2) Time comercial: o já ligado, ou o único time ativo supervisionado pela dona.
  v_team := v_unit.source_commercial_team_id;
  if v_team is null then
    select count(*), min(t.id::text)::uuid into v_count, v_team from public.commercial_teams t
     where t.empresa_id = v_unit.empresa_id and t.active
       and t.supervisor_user_id = v_unit.franchise_owner_user_id;
    if v_count <> 1 then raise exception 'esperava 1 time da Juliana, achei %', v_count; end if;
  end if;
  if exists(select 1 from private.eva_business_units u
             where u.source_commercial_team_id = v_team and u.id <> v_unit.id) then
    raise exception 'o time já está ligado a outra unidade';
  end if;

  -- 3) Regras de revenda + 30%. O gatilho da migration garante a fila e copia a equipe para ela.
  update private.eva_business_units
     set commercial_model = 'mobimedical_revenda_20261004',
         source_commercial_team_id = v_team,
         external_share_bps = 3000
   where id = v_unit.id;
  update public.commercial_teams set franchise_user_id = v_unit.franchise_owner_user_id, updated_at = now()
   where id = v_team and franchise_user_id is distinct from v_unit.franchise_owner_user_id;

  -- 4) Equipe: a Juliana e os vendedores dela (contas já existentes, papel Vendedor, na empresa).
  insert into public.commercial_team_members(team_id, seller_user_id, active, contract_type)
  values (v_team, v_unit.franchise_owner_user_id, true, v_juliana_type)
  on conflict (team_id, seller_user_id) do update set active = true,
    contract_type = coalesce(excluded.contract_type, public.commercial_team_members.contract_type), updated_at = now();
  for v_item in select * from jsonb_array_elements(v_sellers) loop
    if coalesce(v_item->>'type', '') not in ('CLT', 'MEI') then
      raise exception 'contratação inválida para %', v_item->>'email';
    end if;
    v_user := null;
    select p.id into v_user from public.profiles p
      join public.crm_empresa_members em on em.user_id = p.id and em.empresa_id = v_unit.empresa_id and em.active
     where lower(p.email) = lower(v_item->>'email') and p.active;
    if v_user is null then
      raise exception 'usuário % não existe, está inativo ou não está na empresa', v_item->>'email';
    end if;
    if not exists(select 1 from public.user_roles r where r.user_id = v_user and r.role::text = 'seller') then
      raise exception 'usuário % não tem o papel Vendedor', v_item->>'email';
    end if;
    insert into public.commercial_team_members(team_id, seller_user_id, active, contract_type)
    values (v_team, v_user, true, v_item->>'type')
    on conflict (team_id, seller_user_id) do update set active = true,
      contract_type = excluded.contract_type, updated_at = now();
  end loop;
  perform private.eva_revenda_ensure_intake_queue(v_unit.id);  -- copia a equipe para a fila

  -- 5) A fila da franquia deixa de ser a fila de entrada padrão da empresa (decisão do dono: separar).
  update public.crm_lead_intake_queues set is_default_inbound = false, updated_at = now()
   where commercial_team_id = v_team and is_default_inbound;

  -- 6) Registro auditável.
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_unit.empresa_id, 'commercial.business_unit', v_unit.id, 'commercial.revenda.data_setup',
    'CLEVEL_DECISION',
    jsonb_build_object('script', 'franquia-vendas-20261018', 'teamId', v_team, 'defaultQueue', 'separated',
      'sellers', jsonb_array_length(v_sellers) + 1),
    (select o.user_id from private.eva_c_level_owner o where o.active));
end $$;

-- Conferência: 1 linha, modelo de revenda, 1 fila, 4 vendedores ativos.
select left(u.id::text, 8) as unidade, u.code, u.commercial_model, u.external_share_bps, u.revenda_sales_ready,
       (select count(*) from public.crm_lead_intake_queues q
         where q.commercial_team_id = u.source_commercial_team_id and q.active) as filas,
       (select bool_or(q.is_default_inbound) from public.crm_lead_intake_queues q
         where q.commercial_team_id = u.source_commercial_team_id) as fila_padrao,
       (select count(*) from public.commercial_team_members m
         where m.team_id = u.source_commercial_team_id and m.active) as vendedores_ativos,
       (select string_agg(coalesce(m.contract_type, '—'), ',' order by m.contract_type) from public.commercial_team_members m
         where m.team_id = u.source_commercial_team_id and m.active) as contratacoes
  from private.eva_business_units u where u.id::text like '2d882f4d%';

commit;  -- troque por rollback; se a conferência não estiver certa
```

Depois, logo em seguida: em **Gestão → Revendas**, clique em **Liberar para vender**. Até a liberação, nenhum lead
da IA vai para a franquia, e a venda de um lead da fila da Juliana é **recusada** (`revenda_sales_not_certified`).
Na aba Equipe de /franquia, a Juliana define a **meta do mês** de cada vendedor CLT.

## Revenda Jony

Não precisa de script. Faça pela tela, depois da Execução B:

1. Em Usuários, crie a conta do Jony (papel Gestor de franquia) e inclua-a na empresa MobiMedical. A conta precisa
   ter e-mail ou telefone confirmado.
2. Em Gestão → Revendas, clique em **Nova revenda** e escolha o Jony como líder. A fila dele é criada sozinha.
3. Adicione os vendedores dele (CLT/MEI) e clique em **Liberar para vender**. Com duas franquias liberadas, o
   rodízio da IA passa a alternar entre as duas franquias.

Se já existe uma unidade "Revenda Jony" antiga, desativada ou vazia, ela não atrapalha. A nova recebe outro
código. Antes, confira com a consulta 1 do diagnóstico.
