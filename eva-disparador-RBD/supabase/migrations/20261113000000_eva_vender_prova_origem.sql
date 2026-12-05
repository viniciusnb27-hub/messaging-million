-- eva_vender_prova_origem_20261113 (Eva Vende V1.1, frente A): prova de origem da venda do vendedor.
--
-- Problema (docs/vender/CONTRATO-V1.md, "Pendências de segurança"): a eva_vendedor_venda_criar era
-- SECURITY INVOKER e gravava como authenticated, igual a uma gravação direta do navegador em
-- crm_leads. Quem gravava direto só escapava da checagem de duplicado, mas ganhava a mesma
-- "origem do vendedor" (routing_source = 'field_sale' ou a linha lead_created com o vendedor como
-- autor) que a auditoria da venda e a porta do portal usam.
--
-- O que muda (endurecimento, sem flag nova: o caminho do portal continua igual para o vendedor):
--   1. private.eva_seller_sale_provenance: prova privada de que o lead nasceu pela RPC do portal
--      (lead, empresa, vendedor, origem seller_portal ou field_sale, data). RLS ligada, sem policy e
--      sem GRANT para authenticated/anon; só a RPC grava.
--   2. private.eva_seller_sale_provenance_cutoff: o instante desta migration. Lead antigo (linha
--      lead_created gravada antes desse instante) continua reconhecido pela regra antiga.
--   3. public.eva_vendedor_venda_criar (7 argumentos, mesma assinatura e mesmo retorno) passa a
--      SECURITY DEFINER com as checagens da policy "Sellers insert own CRM leads" no corpo e grava a
--      prova na mesma transação do lead.
--   4. Gatilho em crm_leads: authenticated/anon não gravam routing_source = 'field_sale' (nem no
--      insert nem trocando para field_sale no update). A RPC acima e o casamento do inbound
--      (private.eva_field_claim_lead) são DEFINER e continuam gravando; service_role também.
--   5. private.eva_vender_lead_created_by_seller confia na prova; a regra antiga (linha
--      lead_created do gatilho de auditoria, que o navegador não grava) só vale para linha anterior
--      ao corte. private.eva_sale_origin não muda: já delega para essa função, e o routing_source
--      field_sale passa a ser gravado só pelo servidor.
--
-- A chamada antiga de 5 argumentos (telas antigas, NovaVendaDialog) também passa a DEFINER com o
-- mesmo corpo e retorno, as mesmas checagens e a prova seller_portal (nunca grava field_sale).
-- Não toca provedor, WhatsApp, fila, segredo, Edge Function nem pg_cron.
-- Nenhum dado existente muda.

begin;

-- ── 1. Prova de origem (privada) ─────────────────────────────────────────────────────────
create table if not exists private.eva_seller_sale_provenance (
  lead_id uuid primary key references public.crm_leads(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  seller_id uuid not null references auth.users(id) on delete cascade,
  origin text not null check (origin in ('seller_portal', 'field_sale')),
  created_at timestamptz not null default now()
);
comment on table private.eva_seller_sale_provenance is
  'Prova de que o lead nasceu pela RPC do portal do vendedor (eva_vendedor_venda_criar). Só a RPC grava.';
alter table private.eva_seller_sale_provenance enable row level security;
revoke all on table private.eva_seller_sale_provenance from public, anon, authenticated;
grant select on table private.eva_seller_sale_provenance to service_role;

create table if not exists private.eva_seller_sale_provenance_cutoff (
  singleton boolean primary key default true check (singleton),
  cutoff_at timestamptz not null default now()
);
comment on table private.eva_seller_sale_provenance_cutoff is
  'Instante em que a prova de origem passou a valer; lead_created anterior segue a regra antiga.';
alter table private.eva_seller_sale_provenance_cutoff enable row level security;
revoke all on table private.eva_seller_sale_provenance_cutoff from public, anon, authenticated;
grant select on table private.eva_seller_sale_provenance_cutoff to service_role;
insert into private.eva_seller_sale_provenance_cutoff (singleton, cutoff_at)
values (true, now())
on conflict (singleton) do nothing;

-- ── 2. Criar por produto, agora DEFINER ──────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): grava a prova em private.eva_seller_sale_provenance, que o
-- navegador não alcança, na mesma transação do lead; por isso o insert do lead deixa de passar pela
-- RLS de quem chama e as checagens da policy "Sellers insert own CRM leads" ficam no corpo:
-- login (auth.uid()), vínculo ativo com a empresa (crm_has_empresa_access, na checar_produto),
-- funil da própria empresa que o vendedor alcança (can_access_pipeline), papel seller (ou admin,
-- como a policy "Admins manage CRM leads") e lead atribuído a quem chama. search_path vazio;
-- EXECUTE só para authenticated.
create or replace function public.eva_vendedor_venda_criar(
  p_empresa_id uuid, p_nome text, p_telefone text, p_documento text, p_observacao text,
  p_product_code text, p_origem text default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_nome text:=btrim(coalesce(p_nome,''));
  v_doc text:=regexp_replace(upper(coalesce(p_documento,'')),'[^0-9A-Z]','','g');
  v_product text:=upper(btrim(coalesce(nullif(btrim(p_product_code),''),'MOBIMEDICAL')));
  v_origem text:=lower(btrim(coalesce(p_origem,'')));
  v_cpf text; v_cnpj text; v_chk jsonb; v_lead uuid; v_pipeline uuid; v_stage uuid;
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para criar uma venda.' using errcode='42501';
  end if;
  if char_length(v_nome) not between 2 and 200 then
    raise exception 'Informe o nome do cliente.' using errcode='22023', hint='nome_invalido';
  end if;
  if v_doc<>'' and char_length(v_doc) not in (11,14) then
    raise exception 'CPF ou CNPJ inválido.' using errcode='22023', hint='documento_invalido';
  end if;
  if v_origem not in ('','pap') then
    raise exception 'Origem da venda inválida.' using errcode='22023', hint='origem_invalida';
  end if;
  v_cpf:=case when char_length(v_doc)=11 then v_doc end;
  v_cnpj:=case when char_length(v_doc)=14 then v_doc end;
  -- A checar_produto confere login, vínculo com a empresa e flags (42501/0A000) antes de tudo.
  v_chk:=public.eva_vendedor_venda_checar_produto(p_empresa_id,p_telefone,v_cpf,v_cnpj,v_product);
  if v_chk->>'status'='sem_funil' then
    raise exception 'Este produto ainda não tem funil de vendas nesta empresa.'
      using errcode='22023', hint='produto_sem_funil';
  end if;
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(
    'eva_vendedor_venda:'||p_empresa_id::text||':'||(v_chk->>'telefone'),0));
  if coalesce(v_cpf,v_cnpj) is not null then
    perform pg_advisory_xact_lock(hashtextextended(
      'eva_vendedor_venda_doc:'||p_empresa_id::text||':'||coalesce(v_cpf,v_cnpj),0));
  end if;
  v_chk:=public.eva_vendedor_venda_checar_produto(p_empresa_id,p_telefone,v_cpf,v_cnpj,v_product);
  if v_chk->>'status'='sem_funil' then
    raise exception 'Este produto ainda não tem funil de vendas nesta empresa.'
      using errcode='22023', hint='produto_sem_funil';
  end if;
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  v_pipeline:=(v_chk->>'pipelineId')::uuid;
  v_stage:=(v_chk->>'stageId')::uuid;
  -- O que a RLS fazia no insert do INVOKER: funil e etapa da própria empresa, papel seller com
  -- acesso ao funil (ou admin) e o lead atribuído a quem chama (v_uid, abaixo).
  if not exists (select 1 from public.pipeline_stages s
                   join public.pipelines p on p.id=s.pipeline_id
                  where s.id=v_stage and p.id=v_pipeline and p.empresa_id=p_empresa_id)
     or not coalesce(private.crm_has_empresa_access(p_empresa_id),false)
     or not (
       (coalesce(private.has_role(v_uid,'seller'::public.app_role),false)
         and coalesce(private.can_access_pipeline(v_uid,v_pipeline),false))
       or coalesce(private.has_role(v_uid,'admin'::public.app_role),false)) then
    raise exception 'Você não tem permissão para criar venda neste funil.' using errcode='42501';
  end if;
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,notes,
      assigned_seller_id,position,routing_source)
  values (p_empresa_id,v_pipeline,v_stage,v_nome,v_chk->>'telefone',
      left(coalesce(btrim(p_observacao),''),2000),v_uid,0,
      case when v_origem='pap' then 'field_sale' end)
  returning id into v_lead;
  insert into private.eva_seller_sale_provenance(lead_id,empresa_id,seller_id,origin)
  values (v_lead,p_empresa_id,v_uid,case when v_origem='pap' then 'field_sale' else 'seller_portal' end);
  if coalesce(v_cpf,v_cnpj) is not null then
    perform public.eva_vendedor_venda_documento(p_empresa_id,v_lead,v_cpf,v_cnpj);
  end if;
  return jsonb_build_object('status','criado','leadId',v_lead,'productCode',v_product,
    'whatsappValidado',coalesce((v_chk->>'whatsappValidado')::boolean,false));
end; $$;
revoke all on function public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text) to authenticated;

-- ── 2b. Criar das telas antigas (5 argumentos, NovaVendaDialog), agora DEFINER ─────────────
-- Não vira wrapper da de 7: a de 7 com MOBIMEDICAL procura antes o funil com product_key e lança
-- erro em "sem funil", enquanto esta devolve {"status":"sem_funil"} e só usa a busca antiga
-- (EM_CONTATO + DEGUSTACAO_REALIZADA). Por isso o corpo é o mesmo de 20261031242100, com as
-- checagens da policy no corpo e a gravação da prova (origem seller_portal). Retorno idêntico.
-- SECURITY DEFINER (justificativa): igual à de 7 argumentos acima (grava a prova privada na mesma
-- transação do lead); login, vínculo com a empresa e flag na checar; funil da empresa, papel seller
-- com acesso ao funil (ou admin) e lead atribuído a quem chama no corpo; search_path vazio; EXECUTE
-- só para authenticated.
create or replace function public.eva_vendedor_venda_criar(
  p_empresa_id uuid, p_nome text, p_telefone text, p_documento text default null,
  p_observacao text default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_nome text:=btrim(coalesce(p_nome,''));
  v_doc text:=regexp_replace(upper(coalesce(p_documento,'')),'[^0-9A-Z]','','g');
  v_cpf text; v_cnpj text; v_chk jsonb; v_lead uuid; v_pipeline uuid; v_stage uuid;
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para criar uma venda.' using errcode='42501';
  end if;
  if char_length(v_nome) not between 2 and 200 then
    raise exception 'Informe o nome do cliente.' using errcode='22023', hint='nome_invalido';
  end if;
  if v_doc<>'' and char_length(v_doc) not in (11,14) then
    raise exception 'CPF ou CNPJ inválido.' using errcode='22023', hint='documento_invalido';
  end if;
  v_cpf:=case when char_length(v_doc)=11 then v_doc end;
  v_cnpj:=case when char_length(v_doc)=14 then v_doc end;
  v_chk:=public.eva_vendedor_venda_checar(p_empresa_id,p_telefone,v_cpf,v_cnpj);
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  -- Serializa a mesma venda (empresa + telefone canônico, e o documento quando houver) entre a
  -- checagem e o insert: duas criações ao mesmo tempo não geram dois leads. Depois da trava,
  -- confere de novo (vê o lead que a outra transação acabou de gravar).
  perform pg_advisory_xact_lock(hashtextextended(
    'eva_vendedor_venda:'||p_empresa_id::text||':'||(v_chk->>'telefone'),0));
  if coalesce(v_cpf,v_cnpj) is not null then
    perform pg_advisory_xact_lock(hashtextextended(
      'eva_vendedor_venda_doc:'||p_empresa_id::text||':'||coalesce(v_cpf,v_cnpj),0));
  end if;
  v_chk:=public.eva_vendedor_venda_checar(p_empresa_id,p_telefone,v_cpf,v_cnpj);
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  v_pipeline:=(v_chk->>'pipelineId')::uuid;
  v_stage:=(v_chk->>'stageId')::uuid;
  if not exists (select 1 from public.pipeline_stages s
                   join public.pipelines p on p.id=s.pipeline_id
                  where s.id=v_stage and p.id=v_pipeline and p.empresa_id=p_empresa_id)
     or not coalesce(private.crm_has_empresa_access(p_empresa_id),false)
     or not (
       (coalesce(private.has_role(v_uid,'seller'::public.app_role),false)
         and coalesce(private.can_access_pipeline(v_uid,v_pipeline),false))
       or coalesce(private.has_role(v_uid,'admin'::public.app_role),false)) then
    raise exception 'Você não tem permissão para criar venda neste funil.' using errcode='42501';
  end if;
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,notes,
      assigned_seller_id,position)
  values (p_empresa_id,v_pipeline,v_stage,v_nome,v_chk->>'telefone',
      left(coalesce(btrim(p_observacao),''),2000),v_uid,0)
  returning id into v_lead;
  insert into private.eva_seller_sale_provenance(lead_id,empresa_id,seller_id,origin)
  values (v_lead,p_empresa_id,v_uid,'seller_portal');
  if coalesce(v_cpf,v_cnpj) is not null then
    perform public.eva_vendedor_venda_documento(p_empresa_id,v_lead,v_cpf,v_cnpj);
  end if;
  return jsonb_build_object('status','criado','leadId',v_lead,
    'whatsappValidado',coalesce((v_chk->>'whatsappValidado')::boolean,false));
end; $$;
revoke all on function public.eva_vendedor_venda_criar(uuid,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_criar(uuid,text,text,text,text) to authenticated;

-- ── 3. Gatilho: field_sale só pelo servidor ──────────────────────────────────────────────
-- SECURITY INVOKER de propósito: precisa ver o current_user de quem grava. Dentro de uma RPC
-- DEFINER (venda_criar, eva_field_claim_lead) o current_user é o dono da função e passa; vindo do
-- navegador (PostgREST como authenticated ou anon) é recusado.
create or replace function private.eva_crm_lead_field_sale_guard()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if new.routing_source = 'field_sale'
     and current_user in ('authenticated', 'anon')
     and (tg_op = 'INSERT' or old.routing_source is distinct from 'field_sale') then
    raise exception 'A origem de venda de campo só é gravada pelo portal do vendedor.'
      using errcode = '42501', hint = 'field_sale_server_only';
  end if;
  return new;
end $$;
revoke all on function private.eva_crm_lead_field_sale_guard() from public, anon, authenticated, service_role;

drop trigger if exists eva_crm_lead_field_sale_guard on public.crm_leads;
create trigger eva_crm_lead_field_sale_guard
  before insert or update of routing_source on public.crm_leads
  for each row when (new.routing_source = 'field_sale')
  execute function private.eva_crm_lead_field_sale_guard();

-- ── 4. Lead criado pelo próprio vendedor no portal ───────────────────────────────────────
-- Prova: linha em private.eva_seller_sale_provenance do vendedor (gravada só pela RPC do portal).
-- Lead antigo: a linha lead_created do gatilho de auditoria com o vendedor como autor e como dono
-- na criação, gravada ANTES do corte desta migration (o navegador não grava crm_lead_audit_events e
-- o created_at dela é o do servidor). Em ambos os casos: vendedor ainda dono hoje, lead ativo e
-- origem só balcão (nula) ou Campo (field_sale).
-- SECURITY DEFINER (justificativa): lê crm_leads, crm_lead_audit_events e a prova privada sem
-- depender da RLS de quem chama; fica em private, sem GRANT.
create or replace function private.eva_vender_lead_created_by_seller(
  p_lead_id uuid, p_seller_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_lead_id is not null and p_seller_id is not null and exists (
    select 1 from public.crm_leads lead
     where lead.id = p_lead_id
       and lead.assigned_seller_id = p_seller_id
       and lead.lifecycle_status = 'active'
       and (lead.routing_source is null or lead.routing_source = 'field_sale')
       and (
         exists (
           select 1 from private.eva_seller_sale_provenance proof
            where proof.lead_id = lead.id and proof.empresa_id = lead.empresa_id
              and proof.seller_id = p_seller_id)
         or exists (
           select 1 from public.crm_lead_audit_events audit
            where audit.lead_id = lead.id and audit.empresa_id = lead.empresa_id
              and audit.action = 'lead_created'
              and audit.actor_user_id = p_seller_id
              and audit.metadata ->> 'assigned_seller_id' = p_seller_id::text
              and audit.created_at < (select cutoff.cutoff_at
                                        from private.eva_seller_sale_provenance_cutoff cutoff
                                       where cutoff.singleton))));
$$;
revoke all on function private.eva_vender_lead_created_by_seller(uuid, uuid)
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
