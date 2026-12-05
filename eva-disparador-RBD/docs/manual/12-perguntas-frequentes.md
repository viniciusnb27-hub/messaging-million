---
titulo: Perguntas frequentes
resumo: Respostas curtas para as dúvidas que mais aparecem na diretoria, nas franquias e com clientes.
icone: help
tipo: perguntas
---

# Perguntas frequentes

## Negócio

### A EVA paga as comissões sozinha?

Não. A EVA **calcula e mostra** comissões e participação, mas não paga ninguém. A franquia paga o vendedor; a Yatta paga a franquia, fora do sistema. O repasse automático está pausado.

### O vendedor pode mandar link de pagamento?

Pode, só o padrão de cobrança: o botão "Mandar link de pagamento" no CRM pede o envio da cobrança que já existe para o cliente, com o valor calculado pelo sistema, e a fila envia pelo WhatsApp. Decisão do dono em 04/11/2026. PIX copia e cola montado à mão, QR Code e boleto avulso por WhatsApp continuam proibidos.

O que o código confirma: o pedido só sai com a chave `eva.whatsapp_transacional` ligada na empresa, número validado, entre 8h e 20h de São Paulo e até 48 h depois do pedido (`supabase/migrations/20261031235500_eva_whatsapp_transacional.sql`, seção 10). Quando o Asaas avisa o pagamento, o robô concilia na Eva. Que o portal e o app mostrem a baixa na hora **ainda não foi confirmado** no código; teste com um pagamento real antes de prometer isso ao cliente.

### Quanto a franquia ganha por cliente?

30% do que sobra de cada pagamento depois de 15,5% de imposto e R$ 6,90 por vida de custo LSX. Um Individual (R$ 39,90) rende **R$ 8,04 por mês** para a franquia. Contas completas em [Dinheiro e comissões](dinheiro-e-comissoes.md).

### Quanto o vendedor ganha?

Uma mensalidade do plano vendido, em 3 parcelas, só em venda paga. CLT só sobre o que passar da meta do mês.

### Tem taxa de adesão?

Não. Nem na MobiMedical nem no MobiPedidos. A primeira cobrança é a mensalidade.

### Por que empresa com 5 vidas ou mais vai para um consultor?

Porque a partir de 5 vidas o preço é por faixa (R$ 24,90 a R$ 9,90 por vida) e o pagamento é por fatura mensal, com aceite de faturamento. É uma venda consultiva; a IA passa para a franquia em rodízio.

## Clientes

### O cliente pode experimentar antes?

Sim: **1 consulta grátis por CPF** (degustação). A consulta de teste é custeada pela LSX.

### Quanto custa cancelar?

Antes de 12 meses: **30% da mensalidade × meses que faltam**. Exemplo: R$ 39,90 cancelado no 5º mês = R$ 83,79. Sem multa nos 7 primeiros dias (pessoa física), depois da fidelidade ou se a falha foi nossa.

### Se o cliente cancelar, perde o acesso na hora?

Não, se cancelar pelo portal: o acesso, inclusive dos dependentes, segue até o fim do ciclo já pago. Só perde na hora se a Diretoria cancelar com corte imediato (decisão do dono, 26/10) ou na desistência de 7 dias. Não há devolução do mês já pago, exceto na desistência de 7 dias. No pós-pago de empresa, as vidas seguem até o fim do mês faturado.

### O dependente vê o financeiro do titular?

Não. O dependente tem acesso próprio ao portal para usar o atendimento, mas não vê o Financeiro do titular.

### O que acontece se o cliente atrasar?

Passados **10 dias** do vencimento (a carência), o atendimento fica **suspenso** até pagar, e a fidelidade continua contando. Durante a carência a cliente está **inadimplente**, mas ainda com acesso.

## Sistema

### Por que tanta coisa está "desligada"?

Por regra: tudo que sai da EVA (mensagem, e-mail, cobrança, compra de número, fila) nasce desligado e só liga quando o dono pede. Isso evita que um erro de código mande mensagem ou cobre alguém.

### Posso ligar uma chave eu mesmo?

As chaves por empresa se ligam com `eva_admin_set_feature_flag`, que exige motivo e fica registrado. As que mexem com fornecedor, cobrança ou WhatsApp são **decisão do dono**. Veja [Decisões pendentes](decisoes-pendentes.md).

### O CI está verde. Posso publicar?

Não por isso. CI verde mostra que o código passou nos testes; o deploy é decisão do dono e sai pelo workflow com escopo fechado.

### Dá para voltar para a versão de ontem?

Não. Produção é **só forward-fix**: corrige com um commit novo e publica um SHA novo.

### Os dados dos clientes estão seguros?

Dados de saúde ficam na LSX e no schema privado da EVA, que o navegador não acessa. Cada empresa e cada franquia só vê o que é seu (regras no banco, testadas automaticamente). Cartão não passa pela EVA.

### A EVA aguenta crescer?

Sim. O banco aguenta 60 mil clientes subindo a máquina por etapas (custo estimado de US$ 250 a 350 por mês no Supabase nesse marco). Os limites estão nos fornecedores (LSX, Asaas, chips de WhatsApp), não no banco. Veja [Operação e tecnologia](operacao-e-tecnologia.md#escalabilidade-ate-60-mil-clientes).

### Onde edito este manual?

No GitHub, na pasta `docs/manual/`. Cada capítulo é um arquivo Markdown; um PR pequeno muda o texto, e a tela muda na próxima versão publicada.
