---
titulo: EVA Flow (a diretoria)
resumo: Os seis espaços do portal da diretoria, o que só a diretoria aprova e onde fica cada coisa.
icone: gauge
---

# EVA Flow: o portal da diretoria

**EVA Flow** é o nome, para as pessoas, do portal da diretoria dentro da EVA. É o portal antes chamado de C-Level; no código o papel continua `c_level`. Quem entra vê seis espaços, sempre na mesma ordem, montados a partir de um único arquivo (conferido em 04/11/2026) (`src/lib/eva/c-level-spaces.ts`): o menu, a busca de funções e as páginas de cada espaço leem dali.

| Espaço                                | Para que serve                              | Telas principais                                                                                                                                         |
| ------------------------------------- | ------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Visão geral** (`/dashboard`)        | Números do mês e o que precisa de atenção   | Visão geral, Relatórios, Regras comerciais                                                                                                               |
| **Financeiro** (`/financeiro/gestao`) | Resultado, caixa, compromissos e fechamento | Gestão financeira, DRE, Notas fiscais, Fluxo de caixa, Saldos, Contas, Contas a pagar, **Aprovações financeiras**, Contratos, Fechamento e contabilidade |
| **Comercial** (`/crm`)                | Leads, clientes e conversas                 | Leads e pipeline, Qualidade das conversas, Clientes, Aquisição, Campanhas, Inbox, Conversas, Central de supervisão                                       |
| **Produtos** (`/produtos`)            | Portfólio e planos                          | Portfólio (MobiMedical, MobiPedidos, FreeMobi, Cruzeiro Life e Academy ficam dentro dele), Clínica MobiMedical                                           |
| **Empresa** (`/empresa`)              | Equipe, revendas e BI                       | Visão da empresa, Dados da empresa, Equipe, Usuários, **Revendas**, Quem fez o quê, **BI executivo**                                                     |
| **Sistema EVA** (`/sistema`)          | Integrações, chips, agentes e este manual   | Visão do sistema, Saúde dos sistemas, Integrações, Agentes, Flow e Agentes, Blacklist da EVA, Chips, **Manual e documentação**                           |

> [!DICA]
> A busca de funções do topo do EVA Flow acha qualquer tela pelo nome ou por palavras como "comissão", "chip" ou "multa".

## Três camadas de permissão

Para uma tela abrir, três coisas precisam bater. Se uma falhar, a tela volta para a Visão geral.

```mermaid
flowchart LR
  A([Usuário]) --> B{Papel: Diretoria?}
  B -- sim --> C{Capacidade da tela?}
  C -- sim --> D{Chave ligada na empresa?}
  D -- sim --> E([Tela abre])
  B -- não --> X([Volta para a Visão geral])
  C -- não --> X
  D -- não --> X
```

1. **Papel** (`user_roles`): Diretoria, Administrador, Gestor, Supervisor, Vendedor, Franquia…
2. **Capacidade**: permissão fina, como `finance.management.read`.
3. **Chave de recurso da empresa**: como `eva.executive_management` (que abre este manual) ou `eva.executive_bi`.

Por baixo de tudo, o banco aplica o **isolamento por empresa e por franquia** (RLS). Mesmo que uma tela erre, o banco não entrega linha de outra empresa.

## O dono do EVA Flow

Entre as pessoas da diretoria, uma é o **dono do EVA Flow**, confirmado pelo servidor (`ownerCLevel`). Só ele abre as telas "só dono" (Integrações), liga o atendimento pelo WhatsApp, autoriza campanhas e emite PIX de venda.

> [!PENDENTE]
> **Diretoria (definida pelo dono em 06/11/2026).** Ederson Junior é CEO e Diretor de Produto e é o dono do EVA Flow. Daniel Elias é Diretor Financeiro e Administrativo. Michael Dias é Diretor de Operações e Diretor de Marketing do Grupo. Daniel e Michael têm os papéis `c_level` e `admin` (decisão do dono de 26/10, migrations `20261026800000` e `20261026800100`), então já são da diretoria e operam chips como o dono. Algumas ações exigem **duas pessoas diferentes da diretoria** (por exemplo, comprar número Salvy pela EVA); isso é possível desde que Daniel ou Michael aprove o pedido que outro abriu. Continua pendente decidir quem será o segundo dono do EVA Flow e quais acessos técnicos cada um ganha (GitHub, Supabase, VPS, painéis).

## O que só a diretoria aprova

| Decisão                             | Onde                                    | Como funciona                                                                                                                |
| ----------------------------------- | --------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| Pagamentos e recebimentos internos  | **Financeiro → Aprovações financeiras** | **Revisar → motivo → Aprovar** (ou Rejeitar). A decisão é auditada e **não** dispara transferência, cobrança nem fornecedor. |
| Preço e plano novo                  | **Produtos → MobiMedical (planos)**     | Plano criado pausado, ativado com versão e motivo, **oferta aprovada pelo dono**, vinculada ao portal.                       |
| Referências da participação         | **Empresa → Revendas**                  | Cartões "Imposto de referência" e "Referência LSX por vida" (**Aprovar alíquota**).                                          |
| Liberar ou suspender uma franquia   | **Empresa → Revendas**                  | "Liberar para vender". Sem isso, venda de lead da fila da franquia é recusada.                                               |
| Cortesia da equipe                  | Cartão "Cortesia — equipe interna"      | Conceder a todos os prontos ou pessoa a pessoa; revogar.                                                                     |
| Atendimento e campanhas no WhatsApp | **Sistema EVA → Integrações**           | Ativar atendimento, autorizar números e respostas, com prazo.                                                                |
| Ligar uma chave de recurso          | Banco (`eva_admin_set_feature_flag`)    | Exige motivo e fica auditado.                                                                                                |

> [!ATENCAO]
> **Fechamento da franquia está travado.** Na fila de aprovações, o item de fechamento da franquia aparece como "Base não verificada" e não pode ser aprovado até a NF da MobiMedical e o custo real da LSX serem conferidos.

## BI executivo

**Empresa → BI executivo** mostra o resultado consolidado da EVA e das revendas: faturado, recebido, em aberto e em atraso, por produto e por franquia.

> [!PENDENTE]
> O BI consolidado novo (PR #638) depende de 5 migrations que ainda não estão em produção (registro de produtos, contas de cobrança, entrada de eventos, fluxo comercial, comissão). Elas precisam ser renumeradas ou reconciliadas antes de publicar.

## Onde fica cada coisa (cola rápida)

| Quero…                     | Vá em                                                           |
| -------------------------- | --------------------------------------------------------------- |
| Ver o mês                  | Visão geral                                                     |
| Aprovar um pagamento       | Financeiro → Aprovações financeiras                             |
| Ver quem deve a quem       | /franquia → Comissão (visão da franqueada) e Empresa → Revendas |
| Mudar um preço             | Produtos → MobiMedical (planos)                                 |
| Criar usuário              | Empresa → Usuários                                              |
| Ver se um chip caiu        | Sistema EVA → Chips                                             |
| Saber o que a IA respondeu | Comercial → Inbox                                               |
| Conferir a versão no ar    | `crm.yattatecnologia.com/readyz`                                |
