-- Fluxos: modelo pronto "Pré-cadastro do site" na galeria (public.eva_flow_templates), 28/10.
--
-- Usa os gatilhos novos do #996:
--   * cadastro_portal_concluido -> move o lead para "Qualificado" no funil + boas-vindas curtas.
--   * consulta_gratis_liberada -> espera 24 h; se a consulta não foi usada, um lembrete.
-- O gatilho 'registration.handoff_expired' (frente 42-3) ainda não existe no catálogo de gatilhos dos
-- Fluxos (o validador só aceita eventos do catálogo), então fica de fora; entra quando o catálogo o tiver.
--
-- É só dado: uma linha na galeria. "Usar este modelo" (eva_flow_template_use) cria um fluxo CUSTOM em
-- RASCUNHO, nunca publicado; o motor só executa fluxo publicado e com a flag eva.fluxos_execucao, que
-- segue DESLIGADA. Nenhuma mensagem é enviada aqui. Textos sem preço e com opção de SAIR.
-- Sem função, tabela nem permissão nova.
begin;

insert into public.eva_flow_templates (key, nome, categoria, para_que_serve, quando_usar, resultado_esperado, graph, simulacao, ordem) values
  ('pre_cadastro_site', 'Pré-cadastro do site', 'Cliente',
   $t$Acompanha quem se cadastrou no portal pelo site: move o lead de etapa no funil, dá as boas-vindas e lembra da consulta grátis que ainda não foi usada.$t$,
   $t$Quando a pessoa conclui o cadastro no portal ou quando a consulta grátis é liberada para ela.$t$,
   $t$Cadastro organizado no funil e mais consultas grátis usadas, sem insistir (uma mensagem de boas-vindas e um lembrete).$t$,
   $j${"nodes":[
{"id":"gat_cad","type":"gatilho","label":"Cadastro no portal concluído","position":{"x":0,"y":0},"config":{"event":"cadastro_portal_concluido","params":{}}},
{"id":"etapa","type":"etapa_crm","label":"Move para Qualificado","position":{"x":280,"y":0},"config":{"funnel_key":"QUALIFICADO"}},
{"id":"m_bv","type":"mensagem","label":"Boas-vindas","position":{"x":560,"y":0},"config":{"texto":"Oi, {{nome}}! Seu cadastro no portal está pronto. Qualquer dúvida, é só responder por aqui. Se não quiser receber mensagens, responda SAIR.","canal":"whatsapp","voz":false}},
{"id":"f_cad","type":"fim","label":"Cadastro acompanhado","position":{"x":840,"y":0},"config":{"resultado":"concluido"}},
{"id":"gat_cons","type":"gatilho","label":"Consulta grátis liberada","position":{"x":0,"y":160},"config":{"event":"consulta_gratis_liberada","params":{}}},
{"id":"w24","type":"espera","label":"Espera 24 horas","position":{"x":280,"y":160},"config":{"horas":24,"inteligente":true,"janela":{"inicio":8,"fim":20,"melhor_horario_do_cliente":true,"respeita_limite_do_chip":true}}},
{"id":"usou","type":"condicao","label":"Já usou a consulta?","position":{"x":560,"y":160},"config":{"campo":"consultou","operador":"igual","valor":true,"saida_automatica":true}},
{"id":"m_lemb","type":"mensagem","label":"Lembrete da consulta grátis","position":{"x":840,"y":160},"config":{"texto":"Oi, {{nome}}! Sua consulta grátis continua liberada. Quando quiser usar, é só entrar no portal ou me chamar aqui. Para não receber mais mensagens, responda SAIR.","canal":"whatsapp","voz":false}},
{"id":"f_usou","type":"fim","label":"Consulta usada","position":{"x":840,"y":300},"config":{"resultado":"ganho"}},
{"id":"f_lemb","type":"fim","label":"Lembrete enviado","position":{"x":1120,"y":160},"config":{"resultado":"concluido"}}],
"edges":[
{"id":"e_gat_cad_etapa","source":"gat_cad","target":"etapa"},
{"id":"e_etapa_m_bv","source":"etapa","target":"m_bv"},
{"id":"e_m_bv_f_cad","source":"m_bv","target":"f_cad"},
{"id":"e_gat_cons_w24","source":"gat_cons","target":"w24"},
{"id":"e_w24_usou","source":"w24","target":"usou"},
{"id":"e_usou_f_usou_sim","source":"usou","target":"f_usou","condition":"sim"},
{"id":"e_usou_m_lemb_nao","source":"usou","target":"m_lemb","condition":"nao"},
{"id":"e_m_lemb_f_lemb","source":"m_lemb","target":"f_lemb"}],
"meta":{"modelo":"pre_cadastro_site","diferenciais":{"saida_automatica":{"objetivo":"consulta usada","eventos":["pediu_sair"],"regra":"O lead sai do fluxo na hora em que o objetivo acontece ou ele pede para sair."},"espera_inteligente":{"janela":{"inicio":8,"fim":20,"melhor_horario_do_cliente":true,"respeita_limite_do_chip":true},"regra":"Nada fora de 8h-20h; respeita o horário em que o cliente costuma responder e o limite do chip."},"ia":{"modelo":"nenhum","nos":[],"regra":"Sem IA: só texto pronto e regras (custo zero)."},"tudo_ligado":{"flow":true,"crm":true,"financeiro":false},"regras_travadas":["SAIR vale em todos os chips","sem preço nas mensagens","janela de envio das 8h às 20h","limite de mensagens por chip"],"metricas":["consultas","custo_chip"],"canal":{"principal":"whatsapp","reserva":"email","voz_opcional":false},"supervisor":"Lead preso ou em lugar errado gera aviso do Supervisor com a correção sugerida."}}}$j$::jsonb,
   $j${"lead_ficticio":{"nome":"Maria","status_cliente":"OPORTUNIDADE","vidas":1,"respondeu":false,"pagou":false,"etapa":"NOVO_LEAD"},"passos_esperados":[{"no":"gat_cad","tipo":"gatilho","rotulo":"Cadastro no portal concluído"},{"no":"etapa","tipo":"etapa_crm","rotulo":"Move para Qualificado"},{"no":"m_bv","tipo":"mensagem","rotulo":"Boas-vindas"},{"no":"f_cad","tipo":"fim","rotulo":"Cadastro acompanhado"}],"resultado":"concluido","tempo_previsto_horas":0}$j$::jsonb,
   14)
on conflict (key) do update set nome = excluded.nome, categoria = excluded.categoria,
  para_que_serve = excluded.para_que_serve, quando_usar = excluded.quando_usar,
  resultado_esperado = excluded.resultado_esperado, graph = excluded.graph, simulacao = excluded.simulacao,
  ordem = excluded.ordem, updated_at = now();

commit;
