# Guia do lojista — Celomar Automóveis no EVA Flow

Este guia é para quem toca a loja no dia a dia. Ele explica, passo a passo e
sem termos técnicos, como usar a plataforma de gestão da Celomar: estoque,
clientes, vendas à vista e parceladas, aluguel semanal para motoristas de
aplicativo, cobranças e recebimentos.

As telas deste guia foram tiradas do **modo de demonstração**, com clientes,
carros e valores fictícios. Na sua plataforma aparecem os seus dados reais.
Alguns avisos amarelos de "demonstração" que aparecem nas imagens não existem
na versão de uso.

## Endereços que você vai usar

| Para quê                                 | Endereço                                         |
| ---------------------------------------- | ------------------------------------------------ |
| Site da loja (clientes veem os carros)   | https://celomarautomoveis.com                    |
| Entrar na plataforma de gestão (lojista) | https://gestao.celomarautomoveis.com/login       |
| Segunda via (cliente paga a parcela)     | https://gestao.celomarautomoveis.com/segunda-via |

Dica: salve o endereço de entrada nos favoritos do navegador do computador e
do celular. A plataforma funciona nos dois.

## 1. Primeiro acesso

### 1.1 O convite

O acesso não é criado pela própria pessoa. A Yatta envia um **convite por
e-mail** para o administrador da loja. O convite vale por alguns dias e só pode
ser usado uma vez.

1. Abra o e-mail do convite e clique no link.
2. O navegador abre a tela **Definir senha de acesso**, já com o seu e-mail.
3. Digite a nova senha duas vezes e clique em **Salvar senha e entrar**.

![Tela "Definir senha de acesso", aberta pelo link do convite](guia-lojista/03-definir-senha.png)

Escolha uma senha forte (frase longa, com números) e não use a mesma senha do
e-mail ou do banco. Cada pessoa da equipe deve ter o próprio acesso; não
compartilhe a sua senha.

### 1.2 Entrar no dia a dia

Acesse https://gestao.celomarautomoveis.com/login, digite e-mail e senha e
clique em **Entrar**.

![Tela de entrada da plataforma](guia-lojista/01-entrar.png)

### 1.3 Esqueci minha senha

1. Na tela de entrada, digite o seu e-mail.
2. Clique em **Esqueci minha senha**.
3. Você recebe um e-mail com um link. Ele abre a mesma tela de **Definir senha**.

![Depois de clicar em "Esqueci minha senha", a plataforma confirma o envio do link](guia-lojista/02-esqueci-senha.png)

A mensagem é sempre a mesma, exista ou não o e-mail cadastrado. Isso é de
propósito, para ninguém descobrir quem tem acesso. Se o e-mail não chegar em
alguns minutos, olhe a caixa de spam e confira se digitou o e-mail certo.

## 2. Visão geral do painel

Depois de entrar, você vê a tela **Início**. O menu da esquerda é dividido em
grupos:

- **Veículos**: Estoque, Vendas, Locações e Despesas dos carros.
- **Financeiro**: Recebíveis (todas as parcelas e aluguéis), Operações de
  cobrança e Financeiro.
- **Clientes**: Clientes e empresas.
- Mais abaixo no menu: Contratos, Régua de cobrança (Notificações),
  Importações, Integrações e Configurações.

![Tela Início: carteira, recebido no mês, inadimplência, vendas e frota](guia-lojista/04-inicio.png)

Os quadros do topo mostram, de relance:

- **Carteira a vencer**: quanto ainda vai entrar das vendas parceladas e
  locações, separado em principal (valor dos carros) e juros.
- **Recebido no mês**: o que já foi pago neste mês.
- **Inadimplência**: quanto está vencido e não pago.
- **Vendas do mês**, **ticket médio** (valor médio por venda) e **ocupação da
  frota** (quantos carros de aluguel estão rodando).

Descendo a tela, você vê a inadimplência por faixa de atraso, a situação da
frota de aluguel, os vencimentos dos próximos 7 dias e os clientes com os
maiores atrasos. É uma boa rotina abrir essa tela toda manhã.

![Inadimplência por faixa de atraso e situação da frota de locação](guia-lojista/05-inicio-inadimplencia-frota.png)

## 3. Estoque de veículos e o site

### 3.1 Ver o estoque

Em **Veículos > Estoque** ficam todos os carros, com foto, preço anunciado,
quilometragem, placa (parcialmente escondida), margem estimada e há quantos
dias o carro está parado na loja. Os selos coloridos mostram a situação:
**Disponível**, **Reservado**, **Vendido**, **Alugado** ou **Manutenção**.

Use a busca (placa ou modelo) e os filtros de status, marca, faixa de preço e
dias em estoque para achar um carro rápido.

![Estoque de veículos com filtros e cartões dos carros](guia-lojista/06-estoque.png)

### 3.2 Cadastrar um veículo

1. Clique em **Cadastrar veículo**.
2. Preencha código interno (o seu código do carro), descrição, placa, RENAVAM,
   chassi, marca, modelo, versão, anos de fabricação e modelo, cor,
   combustível, quilometragem, data e custo de aquisição.
3. Em **Uso**, escolha **Estoque** (carro à venda) ou **Motorista de
   aplicativo** (carro da frota de locação).
4. Salve.

![Formulário de cadastro de veículo](guia-lojista/08-estoque-cadastrar-veiculo.png)

Placa, RENAVAM e chassi ficam guardados de forma protegida. Nas listas eles
aparecem só em parte (por exemplo `***2C41`), e completos apenas no contrato.

### 3.3 Fotos, preço e reserva

Clique no cartão do carro para abrir o detalhe. Ali você:

- vê as fotos e escolhe a **capa** (a primeira foto que o cliente vê);
- clica em **Adicionar fotos** (JPG, PNG ou WebP, até 10 MB cada);
- confere preço anunciado, preço mínimo, custos de compra e preparação,
  margem estimada e dias em estoque;
- usa **Editar preço**, **Reservar** (segura o carro para um cliente até uma
  data) ou **Vender** (abre a venda já com o carro escolhido).

![Detalhe do veículo com galeria de fotos, custos, margem e ações](guia-lojista/07-estoque-detalhe-fotos.png)

Reserva vencida é liberada sozinha: no dia seguinte à data limite, o carro
volta para **Disponível**. Se já houver contrato em andamento para ele, a
reserva não é liberada.

### 3.4 Como o carro aparece no site

O site https://celomarautomoveis.com mostra na seção **Carros disponíveis**
todos os carros que estão, ao mesmo tempo:

- com situação **Disponível**;
- com **preço anunciado** preenchido;
- de preferência com **foto de capa** (sem foto aparece um desenho "Foto em
  breve").

![Página inicial do site da Celomar](guia-lojista/09-site-inicio.png)

![Vitrine do site: os carros disponíveis aparecem sozinhos, com preço e botão "Tenho interesse"](guia-lojista/10-site-vitrine.png)

Você não precisa mexer no site. Quando o carro é reservado, vendido ou vai para
manutenção, ele **sai da vitrine sozinho**. Quando volta a ficar disponível,
reaparece. O botão **Tenho interesse** leva o visitante para falar com a loja.

Telefone, WhatsApp, e-mail, endereço e horário do site ainda estão marcados
como "A DEFINIR". Envie esses dados à Yatta para que apareçam no site.

## 4. Cadastrar cliente

Em **Clientes > Clientes e empresas**, clique em **Novo cliente**. O mesmo
cadastro serve para comprador, locatário e motorista.

1. **Tipo de cliente**: Pessoa física (CPF) ou Empresa (CNPJ).
2. **Nome completo** (ou razão social) e **CPF/CNPJ**. A plataforma confere se
   o número é válido.
3. **WhatsApp de cobrança** (com DDD) e/ou **E-mail de cobrança**. Pelo menos
   um dos dois é obrigatório: é para lá que vão o código da segunda via e os
   avisos de vencimento.
4. **Endereço**: usado no contrato.
5. **Motorista**: se o cliente for alugar carro para rodar em aplicativo,
   preencha o **número da CNH** (11 dígitos).
6. Clique em **Cadastrar cliente**.

![Novo cliente: identificação e contato de cobrança](guia-lojista/11-cliente-novo.png)

![Novo cliente: endereço e CNH do motorista](guia-lojista/12-cliente-endereco-cnh.png)

Os dados pessoais ficam protegidos e aparecem mascarados nas listas (por
exemplo `***.***.***-82`). Confira o WhatsApp e o e-mail com o cliente na hora:
se estiverem errados, ele não recebe o código para pagar.

## 5. Venda de veículo

Em **Veículos > Vendas**, clique em **Nova venda** (ou use **Vender** no
detalhe do carro, que já traz o veículo e o preço anunciado).

![Nova venda: veículo, cliente e preço](guia-lojista/13-venda-nova.png)

1. **Ativo**: escolha o carro (só aparecem carros disponíveis).
2. **Cliente, comprador ou locatário**: escolha o cliente já cadastrado.
3. **Preço da venda**: o preço combinado. A plataforma mostra o preço
   anunciado no estoque, mas você pode alterar.
4. Em **Condições de pagamento**, escolha **À vista** ou **Parcelado**.

### 5.1 Venda à vista

Escolha **À vista** e a **Data do pagamento**. A plataforma cria uma única
cobrança no valor total, que o cliente pode pagar por Pix ou boleto.

### 5.2 Venda parcelada (financiamento próprio)

Exemplo usado nas telas: carro de **R$ 58.000**, entrada de **R$ 10.000**,
**24 parcelas** com juros de **1,99% ao mês**.

![Condições de pagamento da venda parcelada](guia-lojista/14-venda-condicoes.png)

Preencha:

- **Entrada**: o valor pago na hora (opcional). O restante é parcelado.
- **Número de parcelas** e **Data da primeira parcela**. As demais vencem no
  mesmo dia dos meses seguintes.
- **Juros do parcelamento (% a.m.)**: o juro do seu financiamento. Com juros,
  a plataforma usa a **Tabela Price** (todas as parcelas iguais). Com 0, as
  parcelas são o valor dividido, sem juros.
- **Multa por atraso (%)**: cobrada **uma vez** quando a parcela atrasa. Ex.:
  2% de uma parcela de R$ 2.534,94 = R$ 50,70.
- **Juros de mora (% a.m.)**: cobrados **proporcionalmente aos dias de
  atraso**. Ex.: 1% ao mês dá cerca de 0,033% por dia.
- **Carência (dias)**: dias depois do vencimento em que ainda não se cobra
  multa nem mora. Com 0, a multa vale a partir do dia seguinte ao vencimento.
- **Desconto até o vencimento (%)**: desconto para quem paga em dia ou antes.
  0 = sem desconto.

Os campos já vêm com os valores sugeridos para a Celomar (1,99% a.m. de juros,
2% de multa e 1% a.m. de mora). Altere se a negociação for diferente.

Logo abaixo aparece a **Prévia das parcelas**, antes de salvar:

![Prévia das parcelas: valor da parcela, total pago, total de juros e cronograma completo](guia-lojista/15-venda-previa-parcelas.png)

No exemplo: valor financiado R$ 48.000,00, **24 parcelas de R$ 2.534,94**,
total de juros R$ 12.838,51 e total pago R$ 70.838,51 (já com a entrada). A
tabela mostra, mês a mês, quanto de cada parcela é juro, quanto abate a dívida
(amortização) e o saldo que falta. Pode haver ajuste de centavos em uma
parcela.

Confira com o cliente e clique em **Salvar**.

> **Importante: os valores ficam travados no contrato.** Juros, multa, mora,
> carência e desconto são gravados no momento do cadastro e **não mudam
> depois**, nem se a loja trocar os valores sugeridos. Se for preciso mudar as
> condições de um contrato já feito, use a **Renegociação** (capítulo 9).

### 5.3 Lista de vendas

Em **Vendas** você vê os contratos (`VDA-...`), comprador, veículo, forma de
pagamento, valores, situação do contrato e da **transferência** do veículo.

![Lista de vendas com o botão Contrato](guia-lojista/16-vendas-lista.png)

## 6. Gerar o contrato

Em **Vendas** ou **Locações**, clique em **Contrato** na linha do acordo. A
plataforma monta o contrato com os dados do cadastro (partes, veículo, preço,
entrada, parcelas, juros, multa e mora) e abre a janela de impressão do
navegador. Ali você **imprime** ou escolhe **Salvar como PDF**.

![Minuta do contrato de compra e venda com pagamento parcelado](guia-lojista/17-contrato-minuta.png)

> O texto é uma **minuta** e traz o aviso "sujeita a revisão jurídica". Antes
> de usar com clientes, o advogado da Celomar precisa revisar e aprovar os
> modelos de **compra e venda parcelada** e de **locação para motorista de
> aplicativo**, inclusive a cláusula de vencimento antecipado. Linhas em
> branco no contrato (endereço, cor, RENAVAM etc.) indicam dados que faltam no
> cadastro: complete o cadastro e gere de novo.

Se o pop-up for bloqueado, autorize pop-ups para
`gestao.celomarautomoveis.com` no navegador.

## 7. Locação semanal para motoristas de aplicativo

### 7.1 Nova locação (entrega do carro)

Em **Veículos > Locações**, clique em **Nova locação**.

![Nova locação de veículo](guia-lojista/18-locacao-nova.png)

Preencha:

- **Ativo** (carro da frota) e **Cliente/locatário** (o motorista).
- **Valor da locação** (ex.: R$ 650,00) e **Frequência**: **Semanal**.
- **Caução**: valor de garantia (ex.: R$ 1.300,00). Ela é cobrada como as
  outras cobranças e fica guardada para o acerto final.
- **Início**, **Fim** (opcional) e **Primeiro vencimento**.
- **Quilometragem inicial** (km na entrega), **Limite por período** (km
  liberados por semana) e **Excedente por km** (quanto custa cada km a mais).
- **Plataforma** (Uber, 99…), quem paga **Manutenção** e **Seguro**.
- **Multa, mora e carência** do aluguel atrasado. Locação **não tem juros de
  parcelamento**.

![Condições da locação: km, plataforma, manutenção, seguro, multa e mora](guia-lojista/19-locacao-condicoes.png)

Clique em **Salvar**. A plataforma passa a gerar sozinha as cobranças de cada
semana.

### 7.2 Acompanhar a locação

A lista mostra todos os contratos (`LOC-V-...`), motorista, carro, valor,
dia de vencimento, quilometragem e situação (**Ativa**, **Em atraso**…).
Clique no número do contrato para abrir o detalhe.

![Lista de locações](guia-lojista/20-locacoes-lista.png)

![Detalhe da locação: valor semanal, saldo, atraso, caução, km e franquia](guia-lojista/21-locacao-detalhe.png)

O detalhe reúne tudo do contrato: valor semanal, saldo em aberto e em atraso,
caução (quanto já foi paga), km atual, franquia, calendário de cobranças e a
**Linha do tempo** com tudo o que aconteceu (pagamentos, leituras de km,
cobranças geradas).

Se o motorista atrasar, a locação pode ser marcada como **bloqueada** depois
do número de dias de atraso definido em **Regras**. O bloqueio é um aviso para
a loja agir (cobrar, recolher o carro); a plataforma não desliga o carro.

### 7.3 Ações do dia a dia

No quadro **Ações do contrato**, escolha a aba:

- **Km e vistoria**: registre a quilometragem atual. Se passou do limite,
  marque **Cobrar excedente agora**. Pode registrar também uma vistoria
  periódica (combustível, avarias, fotos).

  ![Registrar km e vistoria](guia-lojista/22-locacao-km.png)

- **Multa**: multa de trânsito do período do aluguel. Informe o auto de
  infração (AIT), data e hora, infração, local, valor, taxa administrativa e a
  parte do motorista (%). A plataforma gera a cobrança para o motorista.

  ![Registrar multa de trânsito para repassar ao motorista](guia-lojista/23-locacao-multa.png)

- **Cobrança avulsa** (avaria, taxa etc.), **Troca de veículo**, **Bloqueio** e
  **Regras** do contrato.

![Vistorias registradas e multas de trânsito do contrato](guia-lojista/24-locacao-vistorias-multas.png)

### 7.4 Devolução e acerto

Quando o motorista devolve o carro, use a aba **Devolução e acerto**:

1. Informe **data da devolução**, **km na devolução** e **combustível**.
2. Aponte **avarias** e outras **cobranças da devolução** (limpeza, combustível
   faltante etc.).
3. Escolha o que fazer com a **caução**: compensar os débitos e devolver o
   restante, ficar com ela toda ou devolver toda.
4. Clique em **Registrar devolução e acerto**.

![Devolução e acerto final com caução](guia-lojista/25-locacao-devolucao-acerto.png)

A semana em curso é cobrada inteira. Semanas que começariam depois da devolução
são canceladas. A parcela da caução ainda não paga é cancelada também no Asaas.
Se a caução já tiver sido paga, a devolução ao motorista (Pix) é feita pela
loja, fora da plataforma, e registrada em **Devolver caução**.

### 7.5 Cobranças da locação

Na parte de baixo do detalhe ficam todas as cobranças do contrato (aluguel,
caução, excedente de km, multas e avulsas), com vencimento, valor original,
valor atualizado e situação. O botão **Emitir Pix** gera a cobrança na hora,
para enviar ao motorista.

![Cobranças da locação](guia-lojista/26-locacao-cobrancas.png)

## 8. Recebíveis e inadimplência

Em **Financeiro > Recebíveis** ficam **todas** as parcelas de venda e os
aluguéis, com contrato, cliente, carro, número da parcela, vencimento, valor
original, **valor atualizado** (com multa e mora, se atrasada) e situação:
**Em aberto**, **Em atraso**, **Paga**…

![Recebíveis: saldo futuro, vencendo em 7 dias, vencido e lista das parcelas](guia-lojista/27-recebiveis.png)

O botão **Atualizar carteira** recalcula multa e mora das parcelas atrasadas
para o dia de hoje. Esse recálculo também roda sozinho todos os dias.

Rotina sugerida:

1. **Toda manhã**: veja no **Início** os vencimentos de hoje e os maiores
   atrasos.
2. **Atrasos de 1 a 15 dias**: a régua de cobrança avisa o cliente sozinha.
   Confira se ele recebeu.
3. **Mais de 15 dias**: a régua cria uma tarefa de **revisão manual**. Ligue
   para o cliente e combine: pagar o atrasado, renegociar ou, no caso de
   locação, recolher o carro.

## 9. Operações de cobrança

Em **Financeiro > Operações de cobrança** ficam três abas.

### 9.1 Nova cobrança avulsa

Para cobrar algo fora das parcelas do contrato: multa de trânsito, avaria,
taxa de transferência, documentação, manutenção, caução ou outro.

1. Escolha o **Cliente**, e se quiser o **Contrato** e o **Veículo**.
2. Escolha o **Tipo de cobrança** e escreva a **Descrição** (o cliente vê esse
   texto na cobrança).
3. Informe **Valor**, **Vencimento** e, se quiser, dividir em **Parcelas**
   (sem juros).
4. Confira multa, mora e carência e clique em **Registrar cobrança**.

![Nova cobrança avulsa (multa de trânsito)](guia-lojista/28-cobranca-avulsa.png)

### 9.2 Quitação antecipada

Quando o cliente quer pagar o carro todo antes do prazo:

1. Escolha a **venda parcelada**, a **data da quitação** e o que quitar
   (normalmente **todas as parcelas a vencer**).
2. Clique em **Simular quitação**.

![Simulação de quitação antecipada com desconto dos juros](guia-lojista/29-quitacao-antecipada.png)

As parcelas que ainda vão vencer são trazidas para o **valor de hoje**, com
desconto proporcional dos juros, como manda o Código de Defesa do Consumidor.
Parcelas já vencidas continuam sendo cobradas normalmente. Se o cliente
concordar, confirme: a plataforma cria **uma única cobrança** de quitação no
valor calculado. Se ele desistir, cancele a quitação e as parcelas originais
voltam a valer.

### 9.3 Renegociação

Quando o cliente não consegue pagar como combinado:

1. Escolha o **contrato**. A tela mostra o saldo em aberto, o saldo atualizado
   (com multa e mora) e as parcelas.
2. Defina o novo acordo: valor renegociado, número de parcelas, primeiro
   vencimento, frequência, juros, multa, mora, carência e desconto.
3. Escreva o **motivo** (fica no histórico), confira a **prévia do novo
   cronograma** e confirme.

![Renegociação: saldo em aberto, saldo atualizado e parcelas atuais](guia-lojista/30-renegociacao.png)

As parcelas em aberto são **substituídas** por um novo cronograma. O
cronograma antigo e os termos originais **ficam guardados no histórico**: nada
é apagado.

## 10. Régua de cobrança (lembretes automáticos)

Em **Notificações** fica a **Régua de cobrança**: os avisos que a plataforma
manda sozinha para o cliente, com o valor atualizado e o link da segunda via.

![Régua de cobrança das parcelas de venda e do aluguel semanal](guia-lojista/31-regua-cobranca.png)

Configure:

- **Régua ligada**: liga ou desliga tudo. A régua **para sozinha** quando a
  parcela é paga, e nenhum aviso é enviado duas vezes.
- **Envio a partir de / até**: horário em que as mensagens podem sair
  (ex.: das 8h às 20h).
- **Passos das parcelas de venda** (sugestão): 3 dias antes, no dia, 1 dia
  depois, 7 dias depois (aviso + tarefa para a equipe) e 15 dias depois
  (revisão manual).
- **Passos do aluguel semanal**: 1 dia antes e no dia do vencimento.
- Em cada passo: canais (**WhatsApp** e/ou **e-mail**) e a mensagem (use
  **Ver mensagem** para ler o texto). **Adicionar passo** cria um novo aviso.
- Clique em **Salvar régua**. **Voltar ao padrão** desfaz as mudanças.

> **WhatsApp só com autorização do cliente.** Deixe marcada a opção
> **WhatsApp só com opt-in registrado**: a mensagem por WhatsApp só sai para
> quem autorizou receber (por exemplo, por cláusula no contrato ou pedido do
> próprio cliente). Quem pediu para não receber (opt-out) não recebe em
> nenhum canal. Sem autorização, o aviso vai só por e-mail. Para registrar as
> autorizações dos clientes, fale com a equipe Yatta.

## 11. Como o cliente paga (segunda via)

O cliente não precisa de senha nem de cadastro. Ele acessa
https://gestao.celomarautomoveis.com/segunda-via (ou clica em **Pagar minha
parcela** no site, ou no link que a régua manda).

![No site, o botão "Pagar minha parcela" leva à segunda via](guia-lojista/36-site-pagar-parcela.png)

1. Digita o **CPF ou CNPJ** de quem assinou o contrato e clica em **Receber
   código de acesso**.

   ![Segunda via: CPF ou CNPJ](guia-lojista/32-segunda-via-cpf.png)

2. Recebe um **código de 6 números** no WhatsApp ou e-mail cadastrado e digita
   o código. Ele vale por poucos minutos.

   ![Segunda via: código de segurança](guia-lojista/33-segunda-via-codigo.png)

3. Vê as parcelas em aberto (venda e aluguel), com o carro, a placa
   parcialmente escondida, "parcela N de M" e o **valor já atualizado** com
   multa e mora, se estiver atrasada. Escolhe a parcela.

   ![Segunda via: lista de parcelas em aberto](guia-lojista/34-segunda-via-parcelas.png)

4. Escolhe **Pix** (QR code ou "copia e cola") ou **boleto** (linha digitável
   ou PDF).

   ![Segunda via: Pix com código copia e cola e QR code](guia-lojista/35-segunda-via-pix.png)

Oriente o cliente a conferir, no app do banco, se o recebedor e o valor estão
certos antes de confirmar.

**Quando o pagamento aparece como pago na plataforma?**

- **Pix**: em poucos minutos. O Asaas avisa a plataforma e a parcela recebe
  baixa sozinha.
- **Boleto**: depois da compensação bancária, normalmente em 1 a 3 dias úteis.

Você não precisa dar baixa à mão nas parcelas pagas pela segunda via. Se o
cliente pagou por fora (dinheiro, transferência para outra conta), procure a
equipe Yatta para registrar o pagamento de forma correta.

## 12. Importar as planilhas atuais

Para trazer as vendas parceladas e locações que a Celomar já tem em andamento,
use **Importações**.

![Importação Celomar: cinco planilhas modelo](guia-lojista/37-importacao.png)

1. Em cada item, clique em **Baixar modelo**:
   - **clientes.csv**: clientes e motoristas;
   - **veiculos.csv**: carros vendidos ou alugados;
   - **vendas.csv**: vendas parceladas (entrada, valor financiado, taxa,
     parcelas, primeira data);
   - **parcelas.csv**: parcelas já pagas e em aberto (recomendado);
   - **locacoes.csv**: locações semanais (valor, caução, início, motorista).
2. Abra no Excel, **apague as linhas de exemplo** e preencha. Datas como
   `31/12/2026`, valores como `1.234,56`, juros como `1,99`.
3. Salve como **CSV UTF-8** (separado por ponto e vírgula).
4. Clique em **Enviar CSV** em cada item e depois em **Simular importação**.
5. Confira o resultado: erros, duplicidades e o que será criado. **A simulação
   não grava nada.**
6. Só depois de conferir, confirme a importação.

Os códigos (`codigo_cliente`, `codigo_veiculo`, `numero_contrato`) ligam uma
planilha à outra e não podem se repetir. Faça primeiro uma importação com
poucas linhas para testar. Na dúvida, mande as planilhas para a Yatta conferir
antes.

## 13. Configurar o Asaas (recebimentos)

As cobranças da Celomar (Pix e boleto) são emitidas pelo **Asaas**, e o
dinheiro cai na conta Asaas da loja. A configuração fica em **Integrações >
Recebimentos** e normalmente é feita uma vez, junto com a Yatta.

![Integrações: gateway Asaas, ambiente e situação da chave e do webhook](guia-lojista/38-integracoes-asaas.png)

1. **Gateway de recebimento**: deixe **Asaas**.
2. **Ambiente**: **Sandbox (testes)** para testar sem dinheiro real;
   **Produção** quando for cobrar clientes de verdade. Clique em **Salvar
   gateway**.
3. **Chave de API**: no site do Asaas (sandbox.asaas.com nos testes,
   asaas.com na produção), abra **Integrações** e gere uma chave de API. Cole
   no campo **Chave de API**.
4. Clique em **Gerar token do webhook** e **copie o token** (ele aparece só
   essa vez).
5. Clique em **Salvar chave**. A chave fica guardada no cofre do servidor e não
   é mostrada de novo.
6. No Asaas, abra **Integrações > Webhooks** e crie um webhook com o endereço
   mostrado na tela (botão **Copiar URL**), o token do passo 4, API v3, fila de
   sincronização ligada e todos os eventos de cobrança.
7. Volte à plataforma e confira: **Chave configurada** e **Webhook
   configurado**. Faça uma cobrança de teste de valor baixo.

![Passo a passo da chave de API e do webhook do Asaas](guia-lojista/39-integracoes-chave-webhook.png)

> Na imagem acima, o endereço do webhook é o do ambiente de demonstração. Na
> sua plataforma aparece o endereço real do servidor: use sempre o que a tela
> mostrar.

**Cuidados**: a chave do Asaas é como a senha da conta bancária. Não mande por
WhatsApp ou e-mail, não cole em planilha e não mostre em reunião. Se achar que
ela vazou, gere outra no Asaas e cadastre de novo.

## 14. Perguntas frequentes

**Mudei os juros sugeridos. As vendas antigas mudam?**
Não. Cada venda guarda os juros, multa, mora, carência e desconto do dia em
que foi feita. Para mudar um contrato, use a Renegociação.

**O cliente diz que pagou, mas a parcela continua em aberto.**
Pix costuma dar baixa em poucos minutos; boleto, em 1 a 3 dias úteis. Se
passou disso, peça o comprovante e chame a equipe Yatta com o número do
contrato e a data do pagamento.

**O cliente não recebe o código da segunda via.**
Confira no cadastro o WhatsApp (com DDD) e o e-mail de cobrança. Ele pode
clicar em **Não recebi o código** para receber outro.

**O carro não aparece no site.**
Confira se está **Disponível**, com **preço anunciado** e foto de capa. Carro
reservado, vendido, alugado ou em manutenção não aparece.

**Posso apagar uma venda feita errada?**
Contratos e cobranças não são apagados, para manter o histórico. Fale com a
equipe Yatta para cancelar ou corrigir do jeito certo.

**O que é multa e o que é mora?**
Multa é um valor único (ex.: 2%) cobrado quando a parcela atrasa. Mora são os
juros pelos dias de atraso (ex.: 1% ao mês, proporcional aos dias).

**O que é carência?**
São os dias depois do vencimento em que ainda não se cobra multa nem mora. Com
carência de 3 dias, quem paga até 3 dias depois paga o valor normal.

**O motorista levou multa de trânsito. Como cobro?**
No detalhe da locação, aba **Multa** (ou em Operações de cobrança > Nova
cobrança avulsa, tipo Multa de trânsito). Informe o auto de infração e o
valor. A cobrança vai para a segunda via do motorista.

**O contrato saiu com linhas em branco.**
Faltam dados no cadastro do cliente ou do carro (endereço, cor, RENAVAM…).
Complete o cadastro e gere o contrato de novo.

**Os contratos podem ser usados como estão?**
Ainda não. Os modelos são minutas e precisam da revisão do advogado da
Celomar antes do uso com clientes.

**Quem eu procuro em caso de dúvida ou problema?**
A equipe Yatta Tecnologia, pelo canal de suporte combinado com a loja. Informe
o número do contrato (`VDA-...` ou `LOC-V-...`) e, se puder, mande um print
da tela.
