# Cruzeiro Life — perguntas em aberto com a Luto Cruzeiro do Sul

Situação em 23/10/2026. A Cruzeiro Life é o plano de luto da **Luto Cruzeiro do Sul** (plano
funerário com assistência, translado, cremação, ossuário, sepultamento e telemedicina
MobiMedical). Ela aparece na EVA em **Produtos → Cruzeiro Life** (`/produtos/cruzeiro-life`) e
roda no GestorFlow (empresa `luto-cruzeiro`). Mensagens, cobrança e telemedicina estão
**desligadas** até o dono ligar.

Este documento junta as perguntas de negócio que o cliente ainda não respondeu, agrupadas por
assunto e em ordem de prioridade. Para cada uma há uma **sugestão padrão segura**: o que o sistema
faz (ou deve fazer) enquanto a resposta não chega. A sugestão nunca cobra, nunca manda mensagem e
nunca tira direito do cliente sem uma pessoa conferir.

**Fora deste documento, a pedido do dono (23/10):** as regras de custo e preço. São elas: quem paga
e quanto por pessoa, adesão e parcelas, manutenção, reajuste, multa e juros, multa ou devolução no
cancelamento, cobranças avulsas e taxas, preço da telemedicina, condições do contrato pós-pago
EVA × Luto, divisão do pagamento e taxas de boleto/Pix, comissão. Elas seguem como
`PENDENTE_CLIENTE` nas regras da Luto e a venda real fica bloqueada até serem respondidas.

A numeração entre parênteses é a do questionário original
(`products/super-gestor/docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`, seção "Perguntas para a Cruzeiro do
Sul"), para não perder a ligação com as regras (`planRules`).

## Prioridades

- **P0 — trava o primeiro uso real (piloto com famílias de verdade).** Sem a resposta, o sistema só
  roda com dados fictícios.
- **P1 — trava a operação do dia a dia ou a vinda da carteira atual.** Dá para pilotar com a
  sugestão padrão, mas precisa da resposta antes de crescer.
- **P2 — melhora ou fase seguinte.** A sugestão padrão basta por enquanto.

## Resumo

| Prioridade | Assunto                                    | Perguntas                         |
| ---------- | ------------------------------------------ | --------------------------------- |
| P0         | Jurídico e privacidade                     | 37, 39                            |
| P0         | Carência, cobertura e dependentes          | 5, 6, 7                           |
| P0         | Inadimplência                              | 10                                |
| P0         | Óbito e acessos                            | 30, 31, 32                        |
| P0         | Conta de recebimento e formas de pagamento | 12, 13                            |
| P0         | Comunicação                                | 40, 43                            |
| P1         | Vencimento e boleto                        | 1 (só o agrupamento), 4, 41       |
| P1         | Cancelamento                               | 11 (só aviso prévio e reativação) |
| P1         | Telemedicina (operação)                    | 16 (só quem tem direito), 18      |
| P1         | Carteira atual                             | 24, 25, 26, 27, 28, 29            |
| P1         | Vendedores e canais                        | 22, 23                            |
| P1         | Cadastro e domínio                         | 33, 34, 42                        |
| P2         | Portal, nota fiscal e o resto              | 15, 19, 35, 36, 38, 44            |

## P0 — trava o primeiro uso real

### Jurídico e privacidade

| #   | Pergunta                                                                                                                                                                                                                                                                                      | Sugestão padrão segura                                                                                                                                                                                                                                                                 |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 37  | Podem enviar o verso do termo, o regulamento e os anexos? Quem é o advogado que aprova o contrato novo e o aviso de privacidade?                                                                                                                                                              | Nenhuma família real entra antes do termo e do regulamento aprovados. Na homologação, só dados fictícios.                                                                                                                                                                              |
| 39  | A Luto é a controladora e a Yatta a operadora, inclusive no acesso do suporte da Yatta? Já existe contrato de tratamento de dados? Por quanto tempo guardam cada tipo de dado (termo, documentos de dependentes, certidão de óbito)? Os clientes antigos recebem o novo aviso de privacidade? | Luto controladora, Yatta operadora; suporte Yatta só pela sessão de suporte auditada. Dado de óbito e de saúde é sensível: só quem precisa vê (ver 31). Guardar pelo prazo legal do contrato e nada além; carteira antiga só entra depois do contrato de tratamento de dados assinado. |

### Carência, cobertura e dependentes

| #   | Pergunta                                                                                                                                                                                                   | Sugestão padrão segura                                                                                                                                                                                                                                              |
| --- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 5   | Quantos dias de carência para cada benefício (funeral, translado, cremação, ossuário, sepultamento, telemedicina)? Dependente incluído depois tem carência própria? Um atraso suspende ou zera a carência? | Sem número informado, a venda real fica bloqueada (o sistema recusa `PENDENTE_CLIENTE`). Quando vier: dependente novo com carência própria; atraso **suspende**, não zera. "Carência" aqui é prazo até ter direito, não "dias sem multa" (sentido do Celomar).      |
| 6   | O que cada benefício do termo cobre (translado até quantos km ou quais cidades, cremação, ossuário, Cemitério Pedro Fuss)? Qual a área de cobertura?                                                       | Cobertura = o que está escrito no termo assinado, nada além. Área: São José dos Pinhais até a resposta. Pedido fora disso vai para conferência de uma pessoa, nunca é recusado sozinho.                                                                             |
| 7   | Quais parentescos são aceitos, há limite de idade, quantos dependentes no máximo? Todos têm CPF e data de nascimento, inclusive as crianças?                                                               | Aceitar os parentescos do termo atual; sem limite de quantidade no sistema até a resposta. CPF obrigatório para maior de idade; criança pode entrar só com data de nascimento e responsável. (Custo de incluir ou excluir dependente fica fora — é regra de preço.) |

### Inadimplência

| #   | Pergunta                                                                                                                                                                                                       | Sugestão padrão segura                                                                                                                                                                                                                                                            |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 10  | Com quantos dias de atraso suspende a telemedicina, com quantos suspende a cobertura funeral e quando cancela? Como o cliente volta a ficar ativo? O que fazer se acontecer um óbito com mensalidade atrasada? | Nada é suspenso nem cancelado sozinho: a chave `subscriptions.auto_suspend` fica desligada e o atraso só gera um aviso para a equipe. Óbito com atraso **sempre** é atendido e vai para decisão de uma pessoa (nunca recusa automática). Pagou o atrasado, volta a ativo na hora. |

### Óbito e acessos

| #   | Pergunta                                                                                                                                                                                                                      | Sugestão padrão segura                                                                                                                                                                                     |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 30  | Como funciona hoje o atendimento de óbito: quem a família chama, que documentos são pedidos, quais prestadores atendem e quem autoriza?                                                                                       | O acionamento de óbito registra o pedido e chama uma pessoa da Luto; o sistema mostra o direito (carência, situação), mas quem autoriza é sempre uma pessoa. Sem a causa da morte nas anotações.           |
| 31  | O vendedor vê só a própria carteira ou todos os clientes? Quem pode ver dados de falecimento e de telemedicina? Quem pode mudar preço, comissão e divisão? Querem verificação em duas etapas para administrador e financeiro? | Vendedor vê só a própria carteira (já é assim). Falecimento e telemedicina: só administrador e atendimento de óbito. Mudar regra: só o administrador. Duas etapas ligadas para administrador e financeiro. |
| 32  | Quantas pessoas da Luto vão usar o sistema e com quais funções (dono, financeiro, atendimento, supervisor, vendedor)? Quem aprova a entrada e a saída de cada acesso?                                                         | Começar com um administrador da Luto, que convida o resto. Todo acesso nasce pelo convite; ninguém entra com cadastro aberto. A saída de um funcionário é feita pelo administrador no mesmo dia.           |

### Conta de recebimento e formas de pagamento

| #   | Pergunta                                                                                                                             | Sugestão padrão segura                                                                                                                                                           |
| --- | ------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 13  | **Confirmação:** receber pelo Asaas, com conta própria no CNPJ da Luto. Já têm conta no Asaas? A Paglog só entra se fizerem questão. | Asaas próprio da Luto (decisão do dono, 17/10). Enquanto a conta não existir, cobrança desligada; na homologação, só o sandbox da Luto. Nunca usar a conta Asaas da MobiMedical. |
| 12  | Quais formas de pagamento aceitam hoje e querem manter: boleto, Pix, cartão recorrente, carnê, cobrador, dinheiro no balcão?         | Pix e boleto (o que o sistema já faz). Pagamento no balcão ou por cobrador: baixa manual por uma pessoa do financeiro, com registro de quem deu a baixa.                         |

### Comunicação

| #   | Pergunta                                                                                                                                                                                                            | Sugestão padrão segura                                                                                                                                                                                                                     |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 40  | A Luto tem um número de WhatsApp próprio que pode ser ligado à EVA? Os clientes autorizaram receber mensagens? Em que dias e horários saem os lembretes? O código da segunda via chega por WhatsApp, SMS ou e-mail? | Mensagens desligadas até haver número próprio e autorização dos clientes. Quando ligar: só para quem autorizou, em dia útil das 9h às 18h, respeitando quem pedir para sair. Código da segunda via por e-mail até o WhatsApp estar ligado. |
| 43  | Qual será o e-mail do administrador do sistema em produção?                                                                                                                                                         | Nos testes, um e-mail de teste (nunca o real do cadastro). Produção só com o e-mail informado por escrito pela Luto.                                                                                                                       |

## P1 — trava a operação do dia a dia ou a carteira atual

### Vencimento e boleto

| #   | Pergunta                                                                                                               | Sugestão padrão segura                                                                                              |
| --- | ---------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| 1   | O boleto é um por família ou um por pessoa? (Quem paga e quanto ficam fora: são regra de preço.)                       | Um boleto por família, no nome do titular.                                                                          |
| 4   | O vencimento é um dia escolhido na venda ou um dia único para todos? Quantos dias antes o boleto ou o Pix deve chegar? | Dia escolhido na venda entre 5, 10, 15, 20 e 25. Boleto/Pix disponível 10 dias antes, no portal.                    |
| 41  | Podemos deixar o próprio Asaas mandar o boleto por e-mail ou SMS enquanto o envio pela EVA não fica pronto?            | Não ligar o aviso do Asaas sem o "sim" da Luto; até lá o boleto fica no portal e o atendimento manda quando pedido. |

### Cancelamento

| #   | Pergunta                                                                                                              | Sugestão padrão segura                                                                                                                                                       |
| --- | --------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 11  | Há aviso prévio no cancelamento? Como reativa um plano cancelado? (Multa e devolução ficam fora: são regra de preço.) | Cancelamento só pedido pelo titular e registrado por uma pessoa, valendo no fim do mês pago. Reativação é uma venda nova, com carência nova, salvo decisão do administrador. |

### Telemedicina (operação)

| #   | Pergunta                                                                                                                                                                                              | Sugestão padrão segura                                                                                                                                                                          |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 16  | A telemedicina vem em todo plano ou é vendida à parte? Titular e dependentes têm direito? Há limite de vidas por contrato? (Preço por vida fica fora.)                                                | Telemedicina desligada até a resposta. Quando ligar: titular e dependentes com CPF, só depois da carência e com o plano em dia.                                                                 |
| 18  | Cada pessoa entra no portal da EVA com o próprio CPF para dar consentimento. Tudo bem? Quem consente pelos menores? Quem na Luto inclui e tira vidas? Precisam de carga em lote desde o primeiro dia? | Sim, consentimento individual pelo portal; menor de idade pelo responsável legal. Inclusão e saída de vidas só pelo administrador da Luto, uma a uma no começo; carga em lote depois do piloto. |

### Carteira atual

| #   | Pergunta                                                                                                                                          | Sugestão padrão segura                                                                                                                                                       |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 24  | Onde está a carteira hoje (sistema, planilha ou papel)? Quantos contratos ativos, suspensos e cancelados? Quantas vidas?                          | Planejar a vinda da carteira só depois desta resposta. Até lá, o sistema funciona só com vendas novas.                                                                       |
| 25  | Podem mandar uma amostra pequena, com nomes e CPFs trocados, por canal seguro (não WhatsApp nem e-mail aberto)? CSV com ponto e vírgula ou Excel? | Só amostra anonimizada, por canal seguro combinado com a Yatta. O importador primeiro simula no navegador; nada é gravado sem a conferência da Luto.                         |
| 26  | Qual a data de corte? Quais mensalidades trazer (só abertas, 12 meses ou todo o histórico)? Há boletos já emitidos em outro sistema?              | Trazer só as mensalidades em aberto a partir da data de corte; histórico fica no sistema antigo. Boleto já emitido fora nunca é cobrado de novo (entra como "emitido fora"). |
| 27  | Os clientes antigos mantêm exatamente as condições atuais? A telemedicina será oferecida a eles por um aditivo?                                   | Clientes antigos mantêm as condições atuais. Telemedicina só por aditivo assinado.                                                                                           |
| 28  | Querem trazer pessoas já falecidas e atendimentos já feitos, ou só os planos ativos?                                                              | Só planos ativos e suspensos. Sem pessoas falecidas e sem causa de morte.                                                                                                    |
| 29  | Os contratos em papel serão digitalizados? O nome do arquivo pode ser o número do contrato? Quem na Luto aprova cada lote?                        | PDF nomeado pelo número do contrato. Cada lote aprovado por uma pessoa da Luto antes de gravar; lote pode ser desfeito.                                                      |

### Vendedores e canais

| #   | Pergunta                                                                                                                                                  | Sugestão padrão segura                                                                                   |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| 22  | Podem mandar a lista dos cerca de 15 vendedores (nome, código, equipe e supervisor), sem CPF por enquanto? Cada cliente antigo está ligado a um vendedor? | Cadastrar vendedores só com nome, código e equipe. Cliente antigo sem vendedor fica com a "casa" (Luto). |
| 23  | Os vendedores vão vender pelo Cruzeiro Life, pela EVA ou pelos dois? O contrato com a Yatta inclui vendas pela EVA?                                       | Só pelo Cruzeiro Life. Venda pela EVA fica desligada até o contrato Luto × Yatta prever.                 |

### Cadastro e domínio

| #   | Pergunta                                                                                                                                                               | Sugestão padrão segura                                                                                                                                  |
| --- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 33  | A Luto aluga imóveis? Se não, podemos desligar o módulo de Gestão de Imóveis do cadastro dela?                                                                         | Desligar o módulo de imóveis (some da tela da Luto).                                                                                                    |
| 34  | Só a unidade de São José dos Pinhais ou há outras unidades e pontos de venda?                                                                                          | Uma unidade só até a resposta.                                                                                                                          |
| 42  | Quem administra o domínio da Luto na Hostinger, para criar `gestao`, `cliente` e `cadastro`? Os e-mails do sistema saem com o domínio da Luto, e quem libera SPF/DKIM? | Até a resposta, usar o endereço da Yatta (`luto-teste.yattatecnologia.com`) e o remetente da Yatta. Nada é mudado no site nem no e-mail atuais da Luto. |

## P2 — melhora ou fase seguinte

| #   | Pergunta                                                                                                                                                                                                                      | Sugestão padrão segura                                                                                           |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| 15  | A Luto emite nota fiscal de serviço sobre adesão e mensalidade? Quem é o contador?                                                                                                                                            | O sistema não emite nota; a Luto segue como faz hoje.                                                            |
| 19  | Quais clientes já têm telemedicina hoje, e por qual empresa?                                                                                                                                                                  | Não importar telemedicina de outra empresa; quem já tem segue lá até a Luto decidir.                             |
| 35  | Querem vender pela internet (autocadastro) já no início ou só pelos vendedores?                                                                                                                                               | Só pelos vendedores. Autocadastro fechado.                                                                       |
| 36  | O que o cliente deve ver no portal: contrato, mensalidades, segunda via, dependentes, carteirinha, telemedicina?                                                                                                              | Mensalidades, segunda via, dados do plano e dependentes. Carteirinha e telemedicina depois.                      |
| 38  | **Confirmação:** no começo, registrar o termo assinado em papel (PDF com código de integridade). Depois: aceite eletrônico com código por mensagem ou fornecedor (Clicksign, ZapSign, D4Sign)? (Quem paga o custo fica fora.) | Termo em papel + PDF com código de integridade (decisão do dono, 17/10). Assinatura eletrônica fica para depois. |
| 44  | Quem são os responsáveis por negócio, financeiro, dados, jurídico e operação? Qual o e-mail oficial de suporte (hoje é um Gmail)? Podem mandar o logo?                                                                        | Um contato único da Luto até a lista chegar. Sem logo, a tela usa o nome "Cruzeiro Life".                        |

## Decisões que são do dono (não do cliente)

Não são perguntas para a Luto, mas também travam o uso. Sugestão padrão segura entre parênteses.

- Inativar o titular inativa os dependentes? (Hoje o sistema recusa; manter assim e tratar um a um.)
- Onde roda o agendador das rotinas da Luto e para onde vão os alertas? (Rotinas só manuais; pg_cron só se o dono ligar.)
- Ligar mensagens, cobrança e telemedicina da Cruzeiro Life. (Desligado; cada uma liga à parte, primeiro na Luto de testes.)

## Como registrar uma resposta

1. Anote a resposta neste documento (troque a sugestão por "**Resposta da Luto em DD/MM/AAAA:** …").
2. Se a resposta muda uma regra do sistema, grave o valor nas regras da Luto (`planRules`), como
   explica `products/super-gestor/client-intake/luto-cruzeiro-open-decisions.md`.
3. Quando todas as P0 estiverem respondidas (e as regras de preço também), a Cruzeiro Life pode ir
   para o piloto com um lote pequeno de famílias reais.
