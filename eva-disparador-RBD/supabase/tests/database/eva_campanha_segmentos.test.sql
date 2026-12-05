-- Campanha por segmentos (20261114200000) e checagem de WhatsApp no envio (20261114210000):
-- guardas de coluna em blast_contacts, CHECK das mensagens de abertura e search_path vazio nas
-- duas RPCs SECURITY DEFINER.
begin;
create extension if not exists pgtap with schema extensions;
select plan(15);

select has_trigger('public', 'blast_contacts', 'blast_contacts_segmento_guard',
  'blast_contacts tem a guarda do segmento');
select has_trigger('public', 'blast_contacts', 'blast_contacts_whatsapp_check_guard',
  'blast_contacts tem a guarda da checagem de WhatsApp');
select ok(
  pg_get_triggerdef((select t.oid from pg_trigger t
    where t.tgrelid = 'public.blast_contacts'::regclass and t.tgname = 'blast_contacts_segmento_guard'))
    like '%BEFORE UPDATE ON public.blast_contacts%',
  'a guarda do segmento só cobre UPDATE');
select ok(
  pg_get_triggerdef((select t.oid from pg_trigger t
    where t.tgrelid = 'public.blast_contacts'::regclass and t.tgname = 'blast_contacts_whatsapp_check_guard'))
    like '%BEFORE UPDATE ON public.blast_contacts%',
  'a guarda da checagem só cobre UPDATE');
select ok(
  not exists (select 1 from pg_proc p
    where p.oid in ('private.eva_blast_contacts_segmento_guard()'::regprocedure,
                    'private.eva_blast_contacts_whatsapp_check_guard()'::regprocedure)
      and p.prosecdef),
  'as guardas são SECURITY INVOKER (current_user é quem chama)');

select ok(private.eva_campaign_segment_opening_messages_valid('[]'::jsonb),
  'lista vazia de mensagens vale');
select ok(private.eva_campaign_segment_opening_messages_valid('["Oi, tudo bem?"]'::jsonb),
  'uma mensagem de texto vale');
select ok(not private.eva_campaign_segment_opening_messages_valid('[""]'::jsonb),
  'mensagem vazia não vale');
select ok(not private.eva_campaign_segment_opening_messages_valid('[1]'::jsonb),
  'item que não é texto não vale');
select ok(not private.eva_campaign_segment_opening_messages_valid('{}'::jsonb),
  'objeto no lugar da lista não vale');
select ok(not private.eva_campaign_segment_opening_messages_valid(
    (select jsonb_agg(to_jsonb('msg ' || g)) from generate_series(1, 11) g)),
  'mais de 10 mensagens não vale');
select ok(not private.eva_campaign_segment_opening_messages_valid(
    jsonb_build_array(repeat('a', 1001))),
  'mensagem com mais de 1000 caracteres não vale');
select ok(
  exists (select 1 from pg_constraint c
    where c.conrelid = 'public.blast_campaign_segments'::regclass
      and c.conname = 'blast_campaign_segments_opening_messages_valid'),
  'blast_campaign_segments tem o CHECK das mensagens de abertura');

select is(
  (select p.proconfig from pg_proc p
    where p.oid = 'public.eva_campaign_segment_control(uuid, text, text)'::regprocedure),
  array['search_path=""']::text[],
  'eva_campaign_segment_control roda com search_path vazio');
select is(
  (select p.proconfig from pg_proc p
    where p.oid = 'public.eva_blast_contact_whatsapp_result(uuid, text, uuid)'::regprocedure),
  array['search_path=""']::text[],
  'eva_blast_contact_whatsapp_result roda com search_path vazio');

select * from finish();
rollback;
