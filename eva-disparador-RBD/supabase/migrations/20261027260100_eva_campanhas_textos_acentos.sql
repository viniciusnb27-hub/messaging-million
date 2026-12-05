-- Telas (F5, 27/10): acentos quebrados nos nomes de públicos e campanhas.
--
-- A migration 20260729163816 gravou nomes e descrições de crm_campaign_segments
-- (e um nome de campanha) com texto UTF-8 lido como Windows-1252 ("Â·",
-- "pÃºblico", "â€”"). Aqui:
--   1. private.eva_fix_mojibake(texto): desfaz a dupla codificação; se o texto
--      não tiver sinal de mojibake, volta igual;
--   2. corrige só o texto (name, description) das linhas afetadas. Filtros,
--      público, contatos, status e datas não mudam; nada é apagado.

begin;

create or replace function private.eva_fix_mojibake(p_text text)
returns text
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_out text;
begin
  if p_text is null or p_text !~ '(Ã[¡¢£§©ª­³´µº¼‰“š‡ƒ•Š‚]|Â[·ºª]|â€)' then
    return p_text;
  end if;
  -- Caso comum: o texto inteiro foi lido como Windows-1252. Volta os bytes e lê como UTF-8.
  begin
    v_out := convert_from(convert_to(p_text, 'WIN1252'), 'UTF8');
    if v_out !~ '(Ã[¡¢£§©ª­³´µº¼‰“š‡ƒ•Š‚]|Â[·ºª]|â€)' then
      return v_out;
    end if;
  exception when others then
    v_out := null;
  end;
  -- Texto misto (parte certa, parte quebrada): troca as sequências conhecidas.
  v_out := p_text;
  v_out := replace(v_out, 'â€”', '—');
  v_out := replace(v_out, 'â€“', '–');
  v_out := replace(v_out, 'â€œ', '“');
  v_out := replace(v_out, 'â€˜', '‘');
  v_out := replace(v_out, 'â€™', '’');
  v_out := replace(v_out, 'â€¦', '…');
  v_out := replace(v_out, 'â€¢', '•');
  v_out := replace(v_out, 'Â·', '·');
  v_out := replace(v_out, 'Âº', 'º');
  v_out := replace(v_out, 'Âª', 'ª');
  v_out := replace(v_out, 'Ã¡', 'á');
  v_out := replace(v_out, 'Ã¢', 'â');
  v_out := replace(v_out, 'Ã£', 'ã');
  v_out := replace(v_out, 'Ã©', 'é');
  v_out := replace(v_out, 'Ãª', 'ê');
  v_out := replace(v_out, 'Ã­', 'í');
  v_out := replace(v_out, 'Ã³', 'ó');
  v_out := replace(v_out, 'Ã´', 'ô');
  v_out := replace(v_out, 'Ãµ', 'õ');
  v_out := replace(v_out, 'Ãº', 'ú');
  v_out := replace(v_out, 'Ã¼', 'ü');
  v_out := replace(v_out, 'Ã§', 'ç');
  v_out := replace(v_out, 'Ã‰', 'É');
  v_out := replace(v_out, 'Ã“', 'Ó');
  v_out := replace(v_out, 'Ãš', 'Ú');
  v_out := replace(v_out, 'Ã‡', 'Ç');
  v_out := replace(v_out, 'Ãƒ', 'Ã');
  v_out := replace(v_out, 'Ã•', 'Õ');
  v_out := replace(v_out, 'ÃŠ', 'Ê');
  v_out := replace(v_out, 'Ã‚', 'Â');
  return v_out;
end $$;
revoke all on function private.eva_fix_mojibake(text) from public, anon, authenticated;

update public.crm_campaign_segments
   set name = private.eva_fix_mojibake(name),
       description = private.eva_fix_mojibake(description)
 where name is distinct from private.eva_fix_mojibake(name)
    or description is distinct from private.eva_fix_mojibake(description);

update public.blast_campaigns
   set name = private.eva_fix_mojibake(name)
 where name is distinct from private.eva_fix_mojibake(name);

update public.email_campaigns
   set name = private.eva_fix_mojibake(name)
 where name is distinct from private.eva_fix_mojibake(name);

commit;
