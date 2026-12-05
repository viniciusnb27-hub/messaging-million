# Cruzeiro Life — roteiro de demonstração

Este roteiro prepara uma apresentação de 12 a 15 minutos usando somente o
ambiente de demonstração e dados artificiais. Ele não depende de EVA, Supabase,
Paglog, Asaas, MobiMedical, assinatura ou qualquer provedor externo.

> **Atualizado em 18/10/2026** sobre a base `1ebbd91f`. Mudaram: o CPF de teste
> (o antigo `12345678901` passou a ser recusado, porque a segunda via confere
> os dígitos do CPF), o endereço (o `evaflow.yattatecnologia.com` abre o EVA
> Flow, não a Cruzeiro), as parcelas da segunda via (as antigas eram de veículo
> e de imóvel e não existem na demonstração da Cruzeiro), o painel inicial, o
> endereço da visão 360 e o acesso à área da Yatta. O roteiro foi percorrido
> em 17/10 no modo demonstração local, com um navegador automático.

## Onde abrir a demonstração

| Endereço                                 | Abre a Cruzeiro? | Observação                                                                                                                                                                          |
| ---------------------------------------- | ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `http://localhost:5173` (no computador)  | Sim              | Em `products/super-gestor`, rode `pnpm install` e depois `pnpm dev:web`. O modo demonstração é o padrão. Os testes de navegador usam este mesmo caminho. **Use este para ensaiar.** |
| `https://cruzeiro.yattatecnologia.com`   | Sim              | Demonstração publicada antes desta base, a partir de uma pasta de versão na VPS. Respondia em 17/10, mas é uma versão antiga: partes deste roteiro podem não bater. Ensaie antes.   |
| `https://luto-teste.yattatecnologia.com` | Ainda não existe | Endereço de testes aprovado pelo dono. Será o ambiente de homologação da Luto, com banco de verdade e dados fictícios (frente L9). Não é este roteiro de demonstração.              |
| `https://evaflow.yattatecnologia.com`    | **Não**          | Abre o EVA Flow (operação de veículos) em modo real. Não use na apresentação da Cruzeiro.                                                                                           |

## Antes de começar

Abra uma janela anônima e confirme que a página inicial carrega com o título
**Cruzeiro Life — Gestão de Benefícios**. O topo da tela mostra a marcação
**Demonstração segura**; explique que ela identifica uma demonstração
controlada, com valores sintéticos e sem cobrança real.

Use apenas estes dados de demonstração:

| Dado                   | Valor                               | Uso                                    |
| ---------------------- | ----------------------------------- | -------------------------------------- |
| Responsável            | Carlos Oliveira                     | Início, Clientes e visão 360           |
| Família                | Família Oliveira                    | Lista de clientes e visão 360          |
| CPF de teste           | `529.982.247-25`                    | Segunda via (aceita com ou sem pontos) |
| Código demo            | `123456`                            | Código de acesso da segunda via        |
| Oferta                 | Funeral + Saúde                     | Nova venda (onboarding)                |
| Parcela vencida        | Plano Cruzeiro Vida Familiar        | Segunda via: parcela 3, R$ 92,00       |
| Parcela em dia         | Plano Cruzeiro Proteção Familiar    | Segunda via: parcela 1, R$ 129,90      |
| Acesso da equipe Yatta | `equipe@yatta.com.br`, senha `demo` | Área interna da Yatta (item 5)         |

O CPF acima é um número de teste público, com dígitos verificadores válidos, o
mesmo usado nos testes automáticos do sistema. Os acessos são só da
demonstração: não são contas reais. Não informe CPF, CNPJ, telefone, e-mail ou
dados de uma pessoa real durante a apresentação.

## Sequência sugerida

### 1. Início — 2 minutos

Abra [`/`](http://localhost:5173/).

Mostre os indicadores de **clientes cadastrados**, **vendedores ativos** e
**pendências**, a lista **Precisa de atenção** (pagamento pendente, acesso
pendente, cadastro em revisão) e os **Últimos cadastros**. Os botões "Abrir
clientes", "Abrir equipe", "Abrir contratos" e "Abrir telemedicina" servem de
guia para o resto da apresentação.

Fala sugerida:

> “Esta é a visão operacional do Cruzeiro Life. Os números são fictícios,
> mas representam o que o gestor acompanha no dia a dia: a base de clientes,
> a equipe de vendas e o que está pendente de atendimento.”

### 2. Cliente e visão 360 — 2 minutos

Abra [`/clientes`](http://localhost:5173/clientes) e mostre a `Família
Oliveira`/`Carlos Oliveira` na lista.

Para a visão 360, abra direto
[`/clientes/c360-1`](http://localhost:5173/clientes/c360-1). **Não clique na
família pela lista:** na demonstração, a lista e a visão 360 usam códigos
diferentes e o clique mostra "Cliente não encontrado" (defeito conhecido,
registrado em `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`). O endereço antigo
`/clientes/c-001` também não existe.

Mostre o saldo em aberto, os contratos e acordos, e a separação entre cadastro,
contrato, acesso e benefício.

Fala sugerida:

> “A visão 360 mantém a pessoa como referência única e reúne os produtos
> que ela possui, o relacionamento comercial e o estado financeiro, sem
> precisar procurar o mesmo cliente em telas diferentes.”

### 3. Nova jornada comercial — 3 minutos

Abra [`/onboarding`](http://localhost:5173/onboarding). Escolha
`Funeral + Saúde` e clique em `Continuar`. No titular, use só dados inventados:
um nome fictício, o CPF de teste `529.982.247-25`, uma data de nascimento, um
telefone fictício e um e-mail do domínio de exemplo (`titular@example.com`).
Avance pela família (pode seguir sem dependentes) e pare em **Revise a
simulação**. Não clique em `Concluir simulação`.

Mostre que a jornada calcula uma estimativa do primeiro ciclo e conserva a
separação entre plano funerário e telemedicina. Não conclua assinatura nem
pagamento durante a apresentação. Os preços são de demonstração: os valores
reais da Luto ainda não foram definidos.

Fala sugerida:

> “A mesma jornada pode vender o plano funerário, a telemedicina ou os dois.
> A proposta é calculada antes da confirmação, e cada etapa futura fica pronta
> para receber seus próprios contratos e regras.”

### 4. Financeiro e segunda via — 3 minutos

Abra [`/financeiro`](http://localhost:5173/financeiro) e mostre as faturas da
demonstração (por exemplo, a de Carlos Oliveira, Funeral + Telemedicina). O
aviso no topo fala em "Integração Paglog pendente": explique que a integração
de cobrança ainda não está homologada (a decisão é usar o Asaas da própria
Luto).

**Evite a tela Recebíveis e a parte "Recebíveis de ativos" do Financeiro.**
Elas mostram exemplos de locação de imóvel ("Apartamento Centro"), porque o
cadastro da Luto ainda tem o módulo de Gestão de Imóveis ligado (pergunta 33 de
`docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`).

Depois abra [`/segunda-via`](http://localhost:5173/segunda-via):

1. Informe `529.982.247-25`.
2. Clique em `Receber código de acesso`.
3. Informe `123456` e clique em `Acessar parcelas`.
4. Selecione a parcela `Plano Cruzeiro Vida Familiar` (parcela 3, vencida há
   10 dias, R$ 92,00 já com multa e juros) ou `Plano Cruzeiro Proteção
   Familiar` (parcela 1, em dia, R$ 129,90).
5. Clique em `Emitir Pix` ou `Emitir boleto` e mostre a tela de emissão
   sintética.

Fala sugerida:

> “O CPF sozinho não abre os valores. Primeiro há uma etapa de
> confirmação. Depois o cliente vê apenas suas parcelas e pode emitir a forma
> de pagamento disponível.”

Ao exibir o resultado, diga explicitamente que o código, o Pix, o boleto e o
link são simulados e não devem ser pagos.

### 5. Plataforma e expansão — 2 minutos

A área interna da Yatta só abre para a equipe Yatta. Clique no nome do usuário
no topo, depois em `Sair`, e entre de novo com o e-mail de demonstração
`equipe@yatta.com.br` e a senha `demo`. Depois:

- abra [`/yatta`](http://localhost:5173/yatta) ("Clientes da plataforma") e
  mostre as empresas atendidas;
- abra [`/yatta/fabrica`](http://localhost:5173/yatta/fabrica) ("Fábrica de
  tenants") para apresentar a ideia de uma nova vertical configurável.

Se o cliente perguntar por outros clientes da plataforma, explique que o mesmo
núcleo atende outras operações (por exemplo, patrimônio, vendas, locações e
recebíveis), cada uma no próprio endereço. O endereço desta demonstração abre
só a Cruzeiro Life. Cite outro cliente pelo nome só se o dono autorizar.

Fala sugerida:

> “O núcleo é compartilhado, mas cada operação recebe seu próprio catálogo,
> módulos, regras e identidade. Assim, outra vertical pode usar ativos e
> recebíveis sem criar uma cópia do produto funerário.”

## Rotas de apoio

Use estas páginas somente se houver tempo ou se a conversa pedir mais detalhe:

| Tema               | Rota                 | Observação                      |
| ------------------ | -------------------- | ------------------------------- |
| Vendas             | `/vendas`            |                                 |
| Produtos e ofertas | `/produtos`          |                                 |
| Contratos          | `/contratos`         |                                 |
| Financeiro         | `/financeiro`        | Veja o aviso do item 4          |
| Comissões          | `/comissoes`         |                                 |
| Telemedicina       | `/telemedicina`      |                                 |
| Assistência        | `/assistencia`       |                                 |
| Integrações        | `/integracoes`       |                                 |
| Configurações      | `/configuracoes`     |                                 |
| Fábrica do produto | `/fabrica-produto`   |                                 |
| Faturamento SaaS   | `/yatta/faturamento` | Só com o acesso da equipe Yatta |

## O que não prometer na reunião

- Pagamento, Pix, boleto, assinatura e telemedicina reais.
- Persistência garantida dos cadastros criados na demonstração.
- Homologação de providers, RLS, migrations ou operação financeira real.
- Preços, adesão, carência ou comissão: os valores da Luto ainda não foram
  definidos.
- Data de lançamento: depende das frentes e das respostas listadas em
  `docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`.

Se o cliente perguntar sobre produção, responda que a interface e os fluxos
estão preparados para homologação e que a ativação real depende do ambiente
persistente, dos testes de isolamento, da aprovação jurídica e das integrações
homologadas.

## Recuperação rápida

Se a tela ficar em estado inesperado, volte para `/` e siga a sequência desde o
Início. Se a segunda via permanecer em uma etapa anterior, recarregue a
página e repita com `529.982.247-25` e `123456`. Se você saiu para entrar como
equipe Yatta, saia de novo e entre com `demo@yatta.com.br` (senha `demo`) para
voltar à visão do parceiro. O botão "Reiniciar demonstração", no Início, apaga
os cadastros criados durante o ensaio. Não use dados pessoais para “destravar”
a apresentação.

## Validação

As rotas deste roteiro estão declaradas em `apps/web/src/App.tsx`: `/`,
`/clientes`, `/clientes/:id`, `/onboarding/:id?`, `/financeiro`, `/segunda-via`,
`/yatta`, `/yatta/fabrica` e as rotas de apoio. Os dados vêm de
`apps/web/src/data/mock-data.ts`, `apps/web/src/data/supergestor-data.ts`
(visão 360 `c360-1`) e `apps/web/src/data/cruzeiro-life-payment-mock-data.ts`
(parcelas da segunda via). O CPF de teste é o mesmo de
`apps/web/tests/public-demo-pages.test.ts` e dos testes de navegador da segunda
via.

Em 17/10/2026, o roteiro foi percorrido no modo demonstração local
(`pnpm dev:web`) com um navegador automático: o CPF antigo foi recusado ("Este
CPF não é válido"), o CPF de teste abriu as duas parcelas do plano, o Pix foi
emitido, `/clientes/c360-1` abriu a visão 360, o clique pela lista mostrou
"Cliente não encontrado", a nova venda chegou à revisão, a troca de acesso
(parceiro e equipe Yatta) funcionou e as rotas de apoio abriram (as da Yatta,
só com o acesso da equipe). O site `cruzeiro.yattatecnologia.com` não foi
percorrido. Este roteiro não cria rotas nem altera o comportamento do sistema.
