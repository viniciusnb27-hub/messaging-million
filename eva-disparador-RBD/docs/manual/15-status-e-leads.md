---
titulo: Status do cliente e dono do lead
resumo: Os 8 status do cliente, cortesia, degustação, de quem é o lead, comissão, captação por anúncio e o cadastro na LSX.
icone: route
tipo: secoes
---

# Status do cliente e dono do lead

Regras que o dono definiu em 25/10/2026. Cada regra tem um selo: **em produção**, **publicado e desligado**, **em construção** ou **a confirmar**. Os detalhes estão em [Status do cliente](../empresa/status-do-cliente.md), [Dono e meio do lead](../empresa/dono-e-meio-do-lead.md), [Captação por anúncio](../empresa/captacao-por-anuncio.md) e [Cadastro da Eva na LSX](../empresa/cadastro-eva-lsx.md).

> [!ATENCAO]
> "Em produção" quer dizer que o código já foi publicado. Muita coisa nasce **desligada** e só liga quando o dono autoriza.

## Status do cliente

Cada cliente tem **um** status. Ele diz se há cobrança, se o cliente recebe mensagens e se o acesso está ativo na LSX. Se couber em mais de um, vale o primeiro da lista: cancelado, suspenso, inadimplente, pagante, dependente, cortesia, degustação, oportunidade. Degustação ou cortesia que acaba sem pagamento vira **oportunidade** (nunca cancelado): sem acesso na LSX, mas a Eva segue oferecendo o plano. O status é calculado pelo sistema, nunca digitado.

```status-cartoes

```

```status-tabela

```

```regras status

```

## Cortesia

Plano que **só a Diretoria autoriza**. Liga e desliga pela Eva, com efeito imediato na LSX, e não gera cobrança individual, comissão nem participação. Vendedor e revenda não concedem cortesia. Os 32 pacientes importados da LSX ficam em cortesia até o dono revisar um a um; ninguém revoga em lote.

```regras cortesia

```

## Degustação

O cliente experimenta antes de comprar. A Diretoria escolhe **um** modo por produto: **1 consulta grátis** (padrão decidido pelo dono em 26/10; a consulta vale 30 dias para ser usada) **ou 7 dias de acesso**. O prazo conta da ativação do portal. Trocar o modo só vale para as próximas degustações. Sem cobrança e sem comissão. Se contratar, vira pagante. Hoje a degustação está **ligada** na MobiMedical.

```regras degustacao

```

## Leads e canais

1. A Eva atende primeiro. Se fechar sozinha, a venda é direta da Yatta.
2. Ela passa para uma pessoa só com 5 vidas ou mais, pedido do cliente ou impasse.
3. O repasse para a franquia é em rodízio e o lead fica marcado como da franquia.
4. Canais: anúncio Meta, anúncio Google, site, landing page, redes, WhatsApp, indicação, importação LSX, vendedor, revenda e franquia.

```regras leads

```

## Comissão

Há comissão quando a venda é **paga** e o lead é da franquia. Não há em venda direta da Eva, proposta sem pagamento, multa de cancelamento, degustação, cortesia e dependente. A franquia fica com 30% de (recebido − imposto − custo LSX). Contas feitas em [Dinheiro e comissões](dinheiro-e-comissoes.md).

```regras comissao

```

## Captação por anúncios

Fluxo desejado: anúncio, landing page ou site, a Eva cria o lead, chama no WhatsApp, o cliente se cadastra no portal, paga o PIX e o resultado volta ao anúncio. A IA da Eva não manda link de pagamento por conta própria (o vendedor pode pedir o envio da cobrança padrão) e respeita o pedido de parar de receber mensagens.

```regras captacao

```

## Eva como fonte do cadastro

Nome, e-mail e telefone confirmados na Eva são copiados para a LSX. Não edite paciente direto na LSX: crie e corrija pela Eva. O status (suspenso, cancelado, cortesia) também deve chegar à LSX sozinho.

```regras cadastro

```

> [!PENDENTE]
> Decidido pelo dono em 26/10: a degustação padrão é **1 consulta** grátis. Também decidido: a Diretoria pode cancelar com corte imediato do acesso; cancelando pelo portal, o acesso segue até o fim do ciclo pago. Falta decidir: quem paga o anúncio quando o lead vai para a franquia. A carência de 10 dias antes de suspender fica como está (confirmado pelo dono em 26/10).
