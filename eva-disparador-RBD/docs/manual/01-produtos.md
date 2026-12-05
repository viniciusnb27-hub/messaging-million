---
titulo: Produtos
resumo: Cartão de cada produto do grupo, com preço, estado e o que está ligado.
icone: boxes
---

# Produtos

A EVA vende e opera vários produtos. Cada produto tem um **código único** no banco (`public.eva_products`) e três chaves: **venda**, **cobrança** e **comissão**. Um produto só é vendido quando as três estão ligadas pelo dono. A lista oficial que aparece no EVA Flow fica em `src/lib/eva/product-portfolio.ts`.

```produtos
nome: MobiMedical
resumo: Telemedicina por assinatura, pessoa física e empresas
estado: Em venda
tom: success
preco: Individual **R$ 39,90** · Duplo **R$ 59,90** · Familiar **R$ 89,90** /mês
- Pronto atendimento por vídeo 24h, pela plataforma da LSX
- PIX mensal pré-pago dentro do portal; sem taxa de adesão
- Fidelidade de 12 meses, multa de 30% sobre os meses que faltam
- Empresa 1 a 4 vidas: R$ 39,90 por vida, a IA vende; 5 vidas ou mais: consultor
- App no celular do paciente: código pronto, sem deploy e desligado (capítulo App MobiMedical)
link: /produtos/mobimedical
---
nome: MobiPedidos
resumo: Cardápio digital, loja online e PDV para restaurantes
estado: Planos aprovados
tom: warning
preco: Free **R$ 0** (50 pedidos/mês) · Completo **R$ 99,90** · IA **R$ 199,00** /mês
- Sem fidelidade, sem multa, sem adesão
- O limite do Free é aplicado pelo banco: o 51º pedido do mês é recusado
- Venda, cobrança e comissão continuam desligadas até o dono ligar
- A IA que capta pedidos pelo WhatsApp vem depois
link: /produtos/mobipedidos
---
nome: Cruzeiro Life
resumo: Plano de assistência funeral da Luto Cruzeiro do Sul
estado: Piloto desligado
tom: warning
preco: Preço e custo: definidos com o cliente (ainda não respondidos)
- Roda no GestorFlow, empresa `luto-cruzeiro`
- Mensagens, cobrança e telemedicina desligadas
- Venda real bloqueada até a Luto responder as perguntas em aberto
link: /produtos/cruzeiro-life
---
nome: GestorFlow
resumo: Motor de gestão de clientes, contratos e cobrança para outras empresas
estado: Motor interno
tom: neutral
preco: Não é vendido sozinho: é a base de Cruzeiro Life e Celomar (o preço do SaaS ainda não foi decidido)
- Multi-cliente desde o trem de 03/11: um assistente cria cada cliente novo, sempre desligado
- Clientes registrados: Celomar (veículos e financiamentos) e Luto Cruzeiro do Sul
- Cada cliente é uma "organização" isolada no schema `gestor`
- As 30 funções `gestor-*` ficam desligadas até `GESTOR_EDGE_FUNCTIONS_ENABLED=true`
---
nome: Academy
resumo: Treinamento e certificação dos vendedores
estado: Produto interno
tom: success
preco: Sem cobrança hoje (venda, cobrança e comissão desligadas)
- Trilhas por produto, aulas, provas e certificado
- O roteiro de entrada prevê o treinamento antes de liberar a venda (a trava automática ainda está desligada)
- Pode virar produto vendido por empresa no futuro
link: /academy
---
nome: FreeMobi
resumo: Produto da empresa Freemobi
estado: Depois
tom: neutral
preco: Sem preço definido
- Cadastrado como empresa e produto na EVA
- Sem operação nem venda hoje
link: /produtos/freemobi
```

> [!PENDENTE]
> Escopo e papel no faturamento de **FreeMobi** e **Mondri** (CNPJ, o que cada empresa vende e quem emite a nota). Hoje só a MobiMedical vende pela EVA.

## Como um produto vai do papel para a venda

```mermaid
flowchart TD
  A[Produto cadastrado em eva_products] --> B[Planos criados como rascunho]
  B --> C{Dono aprova os planos?}
  C -- não --> B
  C -- sim --> D[Planos aprovados]
  D --> E[Dono liga venda, cobrança e comissão]
  E --> F[Ofertas vinculadas ao portal]
  F --> G([Produto à venda])
```

- **Aprovar um plano não liga a venda.** São passos separados, de propósito: dá para revisar preço sem risco de cobrar ninguém.
- O vendedor e a IA **nunca digitam preço**: o valor vem do catálogo aprovado e o servidor confere de novo ao salvar.
- Preço escrito à mão no texto (prompt) de um agente antigo é erro e deve ser removido.

## Onde cada produto aparece na EVA

| Produto           | Tela no EVA Flow                                               |
| ----------------- | -------------------------------------------------------------- |
| Portfólio inteiro | **Produtos** (`/produtos`)                                     |
| MobiMedical       | **Produtos → MobiMedical** (os planos moram dentro do produto) |
| MobiPedidos       | **Produtos → MobiPedidos**                                     |
| Cruzeiro Life     | **Produtos → Cruzeiro Life**                                   |
| Academy           | **Produtos → Academy** (`/produtos?produto=academy`)           |
