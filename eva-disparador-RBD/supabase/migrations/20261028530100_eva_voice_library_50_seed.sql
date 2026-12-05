-- Biblioteca das 62 respostas em voz da Eva (28/10), textos aprovados pela coordenação (voz Roberta).
-- Texto genérico: sem nome, CPF, link nem valor personalizado; o dado personalizado vai em texto curto
-- junto do áudio. Os áudios NÃO são gerados aqui: ficam "pending" até o comando de geração
-- (scripts/voice/render-voice-library.mjs), que só roda depois do deploy, pelo coordenador. Os textos
-- antigos ainda sem áudio são aposentados (nunca apagados) porque estes os substituem.
begin;

update private.eva_product_voice_response_library
   set approval_status = 'retired', voice_status = 'retired', updated_at = now()
 where source_version = 'mobimedical-2026-08-31'
   and approval_status = 'approved'
   and voice_status <> 'ready';

insert into private.eva_product_voice_response_library
  (product_id, intent_code, category, question, approved_text, source_version, content_sha256)
select p.id, v.intent_code, v.category, v.question, v.approved_text,
       'voz-economica-2026-10-28', encode(extensions.digest(v.approved_text, 'sha256'), 'hex')
from public.eva_products p
cross join (values
  ('saudacao_abertura_perfil', 'Saudação e apresentação', 'Abertura: para quem é o cuidado', 'Oi! Aqui é a Eva, da MobiMedical. Que bom falar com você! Me conta: você está buscando um cuidado de saúde para você, para sua família ou para sua empresa?'),
  ('saudacao_medico_24h', 'Saudação e apresentação', 'Apresentação da Eva e atendimento 24 horas', 'Oi, tudo bem? Sou a Eva, assistente da MobiMedical. Estou aqui para te ajudar a ter médico na palma da mão, vinte e quatro horas por dia. Como posso te ajudar hoje?'),
  ('saudacao_resposta_ao_disparo', 'Saudação e apresentação', 'Cliente respondeu ao primeiro contato', 'Que bom que você respondeu! Eu sou a Eva, da MobiMedical. Em poucos minutos eu te explico como funciona e você já pode fazer sua primeira consulta.'),
  ('saudacao_recebi_audio', 'Saudação e apresentação', 'Cliente mandou áudio', 'Oi! Recebi seu áudio. Pode falar à vontade, que eu te respondo por aqui mesmo.'),
  ('saudacao_pedir_nome', 'Saudação e apresentação', 'Pedir o nome do cliente', 'Obrigada por chamar a MobiMedical! Me diz seu nome, para eu te atender melhor.'),
  ('como_funciona_telemedicina', 'Como funciona', 'O que é a MobiMedical', 'A MobiMedical é telemedicina: você fala com um médico por vídeo, pelo celular, a qualquer hora do dia ou da noite, sem fila e sem sair de casa.'),
  ('como_funciona_passo_a_passo', 'Como funciona', 'Como funciona a consulta', 'Funciona assim: você chama aqui no WhatsApp, pede a consulta e em poucos minutos recebe o link da vídeo com o médico. É simples assim.'),
  ('como_funciona_24h', 'Como funciona', 'Horário de atendimento', 'Você tem pronto atendimento médico vinte e quatro horas, sete dias por semana, inclusive de madrugada, finais de semana e feriados. E ainda conta com psicólogo orientativo, todos os dias, das nove da manhã às onze da noite.'),
  ('como_funciona_receita_exames', 'Como funciona', 'Receita e exames', 'Na consulta, o médico pode te orientar, pedir exames e passar receita digital, tudo válido em farmácias do Brasil inteiro.'),
  ('como_funciona_sem_aplicativo', 'Como funciona', 'Precisa baixar aplicativo?', 'Você não precisa baixar aplicativo. Dá para fazer tudo por aqui pelo WhatsApp ou pelo nosso portal.'),
  ('como_funciona_especialistas', 'Como funciona', 'Especialistas, psicólogo e nutricionista', 'Além do pronto atendimento vinte e quatro horas e do psicólogo orientativo das nove às vinte e três horas, você também tem acesso a consultas com especialistas, psicólogo e nutricionista, com preço especial para quem é assinante.'),
  ('gratis_boa_noticia', 'Primeira consulta grátis', 'Primeira consulta grátis', 'Tenho uma ótima notícia: a sua primeira consulta é grátis, para você conhecer a MobiMedical sem compromisso.'),
  ('gratis_pedir_dados', 'Primeira consulta grátis', 'Pedir dados para a consulta grátis', 'Para fazer a sua consulta grátis, eu só preciso de alguns dados rapidinho. Vamos começar?'),
  ('gratis_cadastro_feito', 'Primeira consulta grátis', 'Cadastro feito, consulta grátis liberada', 'Prontinho! Seu cadastro está feito e a sua primeira consulta grátis já está liberada. Quando quiser, é só pedir que eu te mando o link.'),
  ('planos_individual_familia', 'Planos e preço', 'Planos individual e família', 'Temos plano individual e plano para a família, e você escolhe o que fica melhor para você. Quer que eu te explique as opções?'),
  ('planos_familia_dependentes', 'Planos e preço', 'Plano família e dependentes', 'No plano família, você inclui seus dependentes e todo mundo fica protegido, com consulta vinte e quatro horas.'),
  ('planos_dados_dependente', 'Planos e preço', 'Dados necessários do dependente', 'Para cada dependente, eu vou precisar do nome, da data de nascimento, do CPF e de um celular. Se for criança, pode ser o seu celular mesmo.'),
  ('preco_consulta_especialista', 'Planos e preço', 'Preço da consulta com especialista', 'A consulta com especialista sai por cento e quarenta e nove reais e noventa, e para quem é assinante cai para noventa e nove e noventa.'),
  ('preco_psicologo_nutricionista', 'Planos e preço', 'Preço de psicólogo e nutricionista', 'Psicólogo e nutricionista saem por setenta e cinco reais a consulta, e para assinante, quarenta e nove e noventa.'),
  ('preco_fidelidade_doze_meses', 'Planos e preço', 'Fidelidade de doze meses', 'O plano tem fidelidade de doze meses, e é justamente isso que garante esse valor mais baixo para você.'),
  ('pagamento_pix_link', 'Pagamento', 'Pagamento por PIX com link', 'O pagamento é por PIX, rapidinho. Vou te mandar o link agora; é só abrir e pagar.'),
  ('pagamento_confirmado_boas_vindas', 'Pagamento', 'Pagamento confirmado: boas-vindas', 'Recebemos o seu pagamento! Seja muito bem-vindo à MobiMedical. Seu plano já está ativo.'),
  ('pagamento_nao_visto', 'Pagamento', 'Pagamento ainda não identificado', 'Ainda não vi o seu pagamento por aqui. Ficou alguma dúvida no PIX? Posso te ajudar.'),
  ('pagamento_link_valido', 'Pagamento', 'Link de pagamento ainda válido', 'Seu link de pagamento ainda está válido. Quando pagar, eu libero tudo na hora para você.'),
  ('consulta_preparando', 'Consulta', 'Preparando a consulta', 'Claro! Vou preparar a sua consulta agora. Em instantes eu te mando o link da vídeo com o médico.'),
  ('consulta_link_pronto', 'Consulta', 'Link da consulta pronto', 'Seu link da consulta já está aqui. É só tocar e aguardar o médico entrar. Procure um lugar tranquilo e com boa internet.'),
  ('consulta_medico_esperando', 'Consulta', 'Médico esperando o cliente', 'O médico já está te esperando. Toque no link para entrar na consulta.'),
  ('consulta_link_nao_abre', 'Consulta', 'Link da consulta não abre', 'Se o link não abrir, me avisa que eu te mando um novo na hora.'),
  ('consulta_pedir_nota', 'Consulta', 'Pedir nota do atendimento', 'Como foi a sua consulta? De zero a dez, que nota você daria para o atendimento?'),
  ('consulta_pedir_indicacao', 'Consulta', 'Cliente gostou: pedir indicação', 'Que bom que você gostou! Se tiver alguém que também precisa de um médico a qualquer hora, me indica que eu cuido dessa pessoa com todo o carinho.'),
  ('objecao_preco', 'Objeções', 'Objeção: está caro', 'Entendo! E justamente por isso a MobiMedical vale a pena: por menos do que uma consulta particular, você tem médico o mês inteiro, a qualquer hora.'),
  ('objecao_ja_tenho_plano', 'Objeções', 'Objeção: já tenho plano de saúde', 'Eu entendo que você já tem plano. A MobiMedical complementa: em vez de esperar dias por uma consulta, você fala com um médico em minutos.'),
  ('objecao_confianca_crm', 'Objeções', 'Objeção: confiança e CRM', 'Fique tranquilo: somos uma empresa séria, com médicos registrados no CRM, e tudo é feito com segurança e sigilo.'),
  ('objecao_vou_pensar', 'Objeções', 'Objeção: vou pensar', 'Sem problema, pode pensar com calma. Enquanto isso, que tal fazer a sua primeira consulta grátis e conhecer na prática?'),
  ('objecao_lgpd', 'Objeções', 'Objeção: meus dados', 'Os seus dados são protegidos pela Lei Geral de Proteção de Dados e usados só para o seu atendimento.'),
  ('objecao_golpe', 'Objeções', 'Objeção: é golpe?', 'Não é golpe, pode ficar tranquilo. Você nunca paga antes de ver tudo explicado, e o pagamento é feito pelo nosso link oficial.'),
  ('b2b_empresas_colaboradores', 'Empresas e NR-1', 'Empresas: colaboradores', 'Para empresas, a MobiMedical cuida de você e dos seus colaboradores, com pronto atendimento médico vinte e quatro horas, sete dias por semana, e psicólogo orientativo das nove às vinte e três horas.'),
  ('b2b_nr1', 'Empresas e NR-1', 'Empresas: NR-1', 'Com a nova NR-1, as empresas precisam cuidar da saúde mental e dos riscos psicossociais no trabalho. A MobiMedical ajuda a sua empresa a cumprir isso de forma simples.'),
  ('b2b_quantas_pessoas', 'Empresas e NR-1', 'Empresas: quantas pessoas', 'Quantas pessoas trabalham na sua empresa? Com essa informação eu já te passo a melhor proposta.'),
  ('b2b_cinco_vidas_consultor', 'Empresas e NR-1', 'Empresas: cinco vidas ou mais', 'Para empresas a partir de cinco vidas, um dos nossos consultores vai preparar uma proposta personalizada para você.'),
  ('suporte_passar_especialista', 'Atendimento e suporte', 'Passar para um especialista', 'Vou te passar agora para um dos nossos especialistas. Ele já recebe o resumo da nossa conversa, então você não precisa repetir nada.'),
  ('suporte_anotado', 'Atendimento e suporte', 'Registro de pedido do cliente', 'Anotado! Já registrei aqui e vamos resolver para você.'),
  ('suporte_desculpa_retorno', 'Atendimento e suporte', 'Pedido de desculpas e retorno', 'Desculpe pelo transtorno. Vou verificar agora e já te dou um retorno.'),
  ('suporte_disponivel_24h', 'Atendimento e suporte', 'Disponibilidade 24 horas', 'Se precisar de qualquer coisa, é só me chamar aqui. Estou disponível vinte e quatro horas.'),
  ('cobranca_vence_em_breve', 'Cobrança', 'Lembrete: vence em breve', 'Passando para lembrar que o seu plano vence em breve. Para não perder o acesso, é só pagar pelo link que eu te mando.'),
  ('cobranca_dia_vencimento', 'Cobrança', 'Lembrete: dia do vencimento', 'Hoje é o dia do vencimento do seu plano. Vou te mandar a segunda via agora.'),
  ('cobranca_em_aberto', 'Cobrança', 'Pagamento em aberto', 'Notei que o pagamento do seu plano está em aberto. Aconteceu alguma coisa? Posso te ajudar a regularizar.'),
  ('retencao_motivo_cancelar', 'Encerramento e retenção', 'Cliente quer cancelar', 'Que pena! Antes de cancelar, posso te perguntar o motivo? Talvez eu consiga uma opção melhor para você.'),
  ('retencao_porta_aberta', 'Encerramento e retenção', 'Cliente desistiu: porta aberta', 'Tudo certo! Se mudar de ideia, é só me chamar. A MobiMedical vai estar aqui para você.'),
  ('encerramento_agradecimento', 'Encerramento e retenção', 'Encerramento da conversa', 'Obrigada pela conversa! Qualquer coisa, é só chamar a Eva. Um abraço e cuide-se!'),
  ('avulsa_sem_plano', 'Consulta avulsa', 'Consulta avulsa sem plano', 'Se você preferir não ter um plano agora, também pode fazer uma consulta avulsa: você paga só pela consulta que usar, sem mensalidade.'),
  ('avulsa_pagamento_pix', 'Consulta avulsa', 'Consulta avulsa: pagamento por PIX', 'A consulta avulsa funciona igual: você paga pelo PIX aqui mesmo no chat e eu já te mando o link da vídeo com o médico.'),
  ('avulsa_dica_plano', 'Consulta avulsa', 'Dica: plano compensa para quem usa muito', 'Uma dica: se você precisa de consultas com frequência, o plano sai bem mais em conta do que pagar avulso, e ainda tem pronto atendimento vinte e quatro horas.'),
  ('preco_plano_individual', 'Preço dos planos', 'Preço do plano Individual', 'O plano Individual sai por trinta e nove reais e noventa por mês, com pronto atendimento médico vinte e quatro horas e psicólogo orientativo das nove às vinte e três horas.'),
  ('preco_plano_duplo', 'Preço dos planos', 'Preço do plano Duplo', 'Para o casal, ou para você mais um dependente, o plano Duplo sai por cinquenta e nove reais e noventa por mês, para as duas pessoas.'),
  ('preco_plano_familiar', 'Preço dos planos', 'Preço do plano Familiar', 'Com dois dependentes, ou seja, você e mais duas pessoas, o plano Familiar sai por oitenta e nove reais e noventa por mês.'),
  ('preco_plano_tres_dependentes', 'Preço dos planos', 'Preço com três dependentes', 'Com três dependentes, você e mais três pessoas, o plano fica cento e oito reais e noventa por mês. E cada pessoa a mais acrescenta só dezenove reais.'),
  ('preco_pagamento_anual', 'Preço dos planos', 'Desconto no pagamento anual', 'Se preferir pagar o ano todo de uma vez, você ganha vinte por cento de desconto. No Individual, por exemplo, fica trezentos e oitenta e três reais e quatro centavos no ano, o que dá menos de trinta e dois reais por mês.'),
  ('preco_perguntar_vidas', 'Preço dos planos', 'Perguntar quantas pessoas incluir', 'Para saber o valor certinho, me diz quantas pessoas você quer incluir, contando com você, que eu já te passo o preço exato.'),
  ('preco_empresa_colaborador', 'Preço dos planos', 'Preço para empresas por colaborador', 'Para empresas, o valor é de trinta e nove reais e noventa por colaborador ao mês, e com cinco vidas ou mais um consultor prepara uma proposta especial.'),
  ('nr1_saude_mental', 'NR-1 para empresas', 'NR-1: plano de Saúde Mental', 'Para a sua empresa cumprir a NR-1, temos o plano de Saúde Mental por vinte e nove reais e noventa por colaborador ao mês, com apoio psicológico orientativo.'),
  ('nr1_pronto_atendimento_mais_nr1', 'NR-1 para empresas', 'NR-1: Pronto Atendimento mais NR-1', 'E se você quiser o cuidado completo, o plano Pronto Atendimento mais NR-1 sai por quarenta e nove reais e noventa por colaborador ao mês: médico vinte e quatro horas e saúde mental juntos.')
) as v(intent_code, category, question, approved_text)
where p.code = 'MOBIMEDICAL'
on conflict (product_id, intent_code, source_version) do nothing;

commit;
