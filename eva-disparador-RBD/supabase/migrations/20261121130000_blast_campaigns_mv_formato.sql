-- Formato de abertura e produto POR CAMPANHA (mensagens variadas).
--   mv_formatos: ids de formato forçados (ex.: {8} = saudação, depois quem fala); null = sorteio normal.
--   mv_marca: produto da campanha (um produto por campanha, em chips separados); null = mobimedical.
-- Aditiva; nenhuma flag e nenhum envio nascem aqui.
begin;

alter table public.blast_campaigns
  add column if not exists mv_formatos smallint[],
  add column if not exists mv_marca text;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'blast_campaigns_mv_formatos_check') then
    alter table public.blast_campaigns
      add constraint blast_campaigns_mv_formatos_check
      check (mv_formatos is null
             or (cardinality(mv_formatos) between 1 and 8
                 and mv_formatos <@ array[1, 2, 3, 4, 5, 6, 7, 8]::smallint[]));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'blast_campaigns_mv_marca_check') then
    alter table public.blast_campaigns
      add constraint blast_campaigns_mv_marca_check
      check (mv_marca is null or mv_marca in ('mobimedical', 'freemobi'));
  end if;
end $$;

commit;
