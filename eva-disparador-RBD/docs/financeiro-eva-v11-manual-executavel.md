Exit code: 0
Wall time: 1.3 seconds
Total output lines: 618
Output:

# Manual Executavel - Financeiro EVA V11

**Status:** aprovado para implementacao em uma release unica  
**Produto:** EVA  
**Repositorio de destino:** `yattatecnologia-stack/eva-disparador`  
**Base de producao:** Supabase `cuzhggjtfamlhdvbzafj`  
**Principio:** evolucao progressiva da V11; nunca restaurar versao nem criar um ERP paralelo.

## 0. Decisoes congeladas para execucao rapida

Esta secao elimina decisoes repetidas durante a implementacao. O agente que encontrar uma alternativa deve seguir esta especificacao; somente uma falha de seguranca, perda de dado ou incompatibilidade comprovada justifica escalar uma decisao ao integrador.

| Decisao                     | Escolha obrigatoria                                                                                                                                                                             |
| --------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Estrategia de release       | Uma branch de release, quatro ramas filhas de trabalho, uma PR final e merge somente com todos os checks verdes.                                                                                |
| Fonte de verdade financeira | Tabelas e RPCs V11 existentes; nao criar um segundo livro, segundo CRM ou segundo motor de comissao.                                                                                            |
| Aprovacoes                  | Uma unica estrutura generica de aprovacao para `receipt` e `expense`, reutilizando as regras de quorum, impedimento e auditoria de payouts.                                                     |
| Caixa e banco               | Reutilizar `eva_cash_forecast`, ledger gerencial e a configuracao Asaas existente. A EVA registra o ciclo financeiro internamente; Asaas fica em homologacao, com chamadas externas bloqueadas. |
| Conciliacao                 | Preparar o modelo e a tela para recebiveis, eventos assinados e divergencias do Asaas. Nao criar cobranca, Pix, transferencia, baixa automatica ou provider call nesta release.                 |
| Comissao                    | Motor V11 e unico escritor; o caminho antigo vira compatibilidade bloqueada, sem nova gravacao pelo frontend.                                                                                   |
| UI                          | Cinco areas, rotas abaixo e componentes V11 existentes; nenhuma tela de exemplo, dashboard paralelo ou biblioteca visual nova.                                                                  |
| Legado chamado ERP          | Remover da experiencia nesta release; manter somente compatibilidade tecnica bloqueada ate PR de remocao segura.                                                                                |
| Efeitos externos            | Nunca ativar, nem em teste: WhatsApp, e-mail, Salvy, pagamento, transferencia, cobranca, provider e filas externas.                                                                             |
| Dependencias                | Nao instalar pacotes. Usar React Router, TanStack Query, Radix, Lucide e o design system ja presentes.                                                                                          |

### 0.1 Contrato minimo ja decidido

O unico objeto persistente novo permitido para o fluxo e `eva_finance_approval_requests`. Ele representa uma decisao interna, nao um lancamento paralelo. Campos minimos: `id`, `empresa_id`, `unidade_id` opcional, `kind` (`receipt` ou `expense`), `subject_id`, `status` (`pending`, `approved`, `rejected`, `reversed`), `idempotency_key`, `requested_by`, `reviewed_by`, `reason`, `review_reason`, `payload` somente com dados operacionais nao sensiveis, `created_at` e `reviewed_at`.

Restricoes obrigatorias:

- unicidade por `empresa_id + kind + idempotency_key`;
- somente uma solicitacao pendente por entidade operacional;
- solicitante nao aprova a propria solicitacao;
- transicao permitida: `pending -> approved|rejected`, `approved -> reversed`;
- toda transicao escreve na auditoria existente;
- RLS sem escrita direta do frontend; somente RPC autorizada.

Os comandos de escrita seguem estes contratos, sem novos endpoints HTTP:

```ts
submitInternalReceipt({ empresaId, installmentId, amountCents, paidAt, confirmationKey, reason, evidenceRef? })
reviewFinancialApproval({ approvalId, decision: 'approved' | 'rejected', reason })
createExpense({ empresaId, unidadeId?, centerId?, amountCents, dueDate, description, idempotencyKey, evidenceRef? })
reverseInternalPayment({ empresaId, paymentId, reversalKey, reason })
```

Todos retornam `{ id, status, idempotent }`. A interface nao calcula saldo, permissao, comissao ou efeito contabil; ela exibe o resultado da RPC.

### 0.2 Fora da release para reduzir prazo sem perda funcional

Estes itens permanecem documentados para evolucao, mas nao bloqueiam a entrega financeira integrada porque nao sao necessarios para o fluxo interno completo:

- conexao bancaria de terceiros, credenciais e importacao de extrato; a integracao Asaas existente permanece somente como contrato tecnico em homologacao e leitura interna de seus registros ja persistidos;
- pagamento, transferencia, Pix, cobranca ou qualquer chamada de provider;
- novo motor de caixa separado do ledger e da previsao V11;
- remocao fisica imediata de tabelas/workers legados, que exige ciclo proprio de preservacao de auditoria;
- redesenho de CRM, DRE, BI, franquia ou home de vendedor ja existentes.

Esses limites reduzem o trabalho sem esconder funcionalidades: o usuario recebe as cinco areas, os fluxos internos e a visao de conciliacao/diferencas; a conexao externa fica propositalmente indisponivel.

### 0.3 Snapshot, leitura obrigatoria e limite de pesquisa

- **Base inicial esperada:** `main` no SHA `1c5ca0d2e8a8c9f0b33e6249b329be94cd6ba4d7`. O integrador confirma o SHA antes de criar a branch. Se a `main` tiver avancado, registra o novo SHA e atualiza somente esta linha antes de iniciar.
- **Limite de pesquisa:** cada agente usa no maximo 15 minutos para localizar um simbolo, migration ou fluxo. Sem evidencia suficiente, registra caminho pesquisado, resultado e bloqueio no quadro de execucao; nao cria uma alternativa por suposicao.
- **Leitura minima antes de editar:** `src/App.tsx`, `src/lib/eva/v11/modules.ts`, `src/lib/eva/v11/api.ts`, `src/pages/FinancePage.tsx`, `src/pages/ErpPage.tsx`, `src/pages/v11/DreV11Page.tsx`, migrations financeiras mais recentes e testes DB6-DB9. Cada agente le tambem somente os arquivos do seu proprio escopo.
- **Congelamento de dependencias:** nao instalar, atualizar ou remover pacote. Nao alterar formatacao global, configuracao de build ou design system fora do necessario para o fluxo.
- **Lista de nao tocar:** CRM de captura de lead, DRE/BI/franquia existentes, autenticacao/SSO, VPS, Edge Functions externas, configuracao de secrets e historico Git. Mudanca nesses pontos exige solicitacao explicita ao integrador.

## 1. Resultado esperado

A EVA passa a ter um unico Financeiro integrado, com dados reais e operacao auditavel. O usuario nao ve um modulo separado chamado "ERP". Contratos, parcelas, recebimentos, contas a pagar, despesas, caixa, DRE, comissoes, aprovacoes e controles vivem dentro da EVA.

Ao final da release, as cinco entradas sao:

1. **Financeiro** - visao consolidada, prioridades, caixa, pendencias e saude financeira.
2. **Operacao** - contratos, contas a receber, contas a pagar e aprovacoes.
3. **Gestao** - DRE, fluxo de caixa, orcamento, dividas, centros e unidades.
4. **Pessoas** - comissoes, equipe, carteira e repasses internos.
5. **Controle** - auditoria, permissoes e compatibilidade tecnica legada desativada.

Nao havera dados de exemplo. Cada tela deve ler dados reais por empresa, unidade e periodo, por meio das RPCs V11 e comandos autorizados.

### 1.1 Politica comercial confirmada - MobiMedical

- **Vendedor PJ:** recebe 100% da **receita bruta total gerada e atribuida a ele**, distribuida em tres competencias mensais a partir do primeiro recebimento confirmado. A base e `gross_receivable`; cada competencia so fica elegivel se o recebimento correspondente estiver confirmado. A tela RH deve exibir simulacao e alerta financeiro destacado, pois essa regra consome 100% da receita bruta atribuida ao vendedor.
- **Franquia:** recebe 30% do valor da venda menos imposto. A base correta e **receita liquida** (`gross_amount_cents - tax_amount_cents`), e nao lucro contabil. A migration cria a base explicita `net_receivable` para nao reutilizar incorretamente `gross_receivable` ou `net_profit`; a taxa e `rate_bps = 3000`. O credito e acumulado a cada recebimento confirmado enquanto o cliente/contrato estiver ativo; nao existe limite de seis meses. O fechamento mensal consolida o saldo e o torna elegivel para aprovacao interna.
- **Vendedor CLT:** segue exclusivamente o plano de remuneracao V11 ativo e sua configuracao de meta, faixa e fechamento.
- Comissao nasce somente depois de recebimento interno confirmado e recebivel disponivel; nao nasce pela assinatura do contrato.
- Payout externo continua bloqueado. A EVA mostra direito, carteira e aprovacao interna, mas nao transfere valores.

**Estado validado em 09/08/2026:** MobiMedical possui cinco contratos legados, uma parcela paga de R$ 652,50 com recebivel disponivel e cinco parcelas pendentes que somam R$ 865,50. Os contratos nao possuem vendedor/alocacao comercial; por isso nao existe comissao, carteira, payout, entitlement ou fechamento para essa empresa. A regularizacao de novos contratos deve ocorrer antes de qualquer calculo de comissao. Nenhum valor historico sera pago ou recalculado automaticamente.

**Decisao de parcelamento e fechamento:** o PJ sempre liquida a comissao em tres competencias mensais, e cada parcela so fica elegivel quando houver recebimento confirmado na competencia correspondente. A franquia nao usa mais seis recebimentos nem limite de recorrencia: todo recebimento confirmado de cliente ativo acumula 30% da receita liquida em seu saldo de franquia. Cada competencia mensal consolida esse saldo, permite aprovacao e libera o repasse interno. A migration substitui a regra historica de seis por recorrencia `while_customer_active` e `payout_mode = 'monthly_close'`, sem valores fixos de tres ou seis no codigo. O modelo V11 atual fixa tres recebimentos para vendedor e deve manter essa regra somente para PJ/CLT, nao para franquia.

### 1.1.1 Flexibilidade de comissao no RH

- Criar uma area RH > Remuneracao com regras versionadas por empresa, tipo de vinculo (PJ/CLT), cargo, franquia e vigencia.
- RH pode criar uma nova versao de regra, alterar percentual, base, duracao, faixas e modo de fechamento para **novos leads** sem editar o historico de contratos ja vinculados.
- Cada lead recebe um snapshot da regra vigente no momento do vinculo comercial. Na conversao em contrato, o snapshot fica imutavel para auditoria; mudanca posterior exige ajuste explicitamente aprovado, nunca recalculo silencioso.
- Para PJ, o padrao inicial e 100% da receita bruta atribuida ao vendedor em tres competencias mensais. Para CLT, usar o plano configurado no RH. Para franquia, usar 30% da receita liquida enquanto o cliente estiver ativo, com fechamento mensal.
- A tela mostra simulacao antes de publicar regra, versao, vigencia, impacto somente futuro e trilha de aprovacao. Regra PJ com base bruta e taxa acima de 50% exige confirmacao de um C-Level antes de vigorar. Nenhuma alteracao de regra envia pagamento ou provider call.

### 1.1.2 Vinculo comercial interno da EVA

- Todo lead possui responsavel comercial, empresa, unidade e, quando aplicavel, franquia responsavel, definidos dentro da EVA.
- O vinculo pode ser alterado enquanto o lead estiver aberto; toda troca registra ator, motivo, data e regra de comissao que sera aplicada.
- Ao converter o lead em contrato, EVA grava o snapshot de responsavel e regra. O contrato nao depende de sistema externo para identificar vendedor ou franquia.
- A interface do CRM deve exigir o vinculo antes de converter para contrato e sinalizar qualquer conversao antiga sem responsavel como pendencia de regularizacao, sem criar comissao retroativa automaticamente.

### 1.1.3 MobiMedical - limpeza de historico pendente de escopo

**Decisao aprovada:** substituir o historico operacional/financeiro legado da MobiMedical por historico novo, preservando a empresa, usuarios, autenticacao, permissoes e capacidades.

- A migration forward-only remove somente registros vinculados a MobiMedical em leads/clientes comerciais, contratos, itens, parcelas, pagamentos, recebiveis, despesas, alocacoes, comissoes, carteira, payouts, eventos/outboxes e agregados/fechamentos financeiros derivados.
- Antes da exclusao, registrar contagem por tabela, SHA da migration, ator, data e hash de integridade no evento administrativo; nao manter copia operacional nem usar rollback.
- A migration falha se encontrar relacionamento para outra empresa ou dado sem escopo seguro. Nenhuma tabela global, usuario, empresa, configuracao de outra empresa ou permissao e apagada.
- Depois da limpeza, criar somente fixtures controlados e novos registros reais por meio do fluxo EVA; nao importar o legado nem calcular comissao retroativa.

### 1.1.4 Aprovacao e publicacao automatica

- Um unico C-Level com capability de aprovacao pode aprovar recebimentos, despesas, fechamento mensal de franquia, regras RH de alto impacto e ajustes.
- A pessoa nao aprova o proprio repasse, propria despesa ou propria regra quando for beneficiaria direta.
- Depois de testes locais, banco, E2E, CI e smoke definidos neste manual estarem verdes, o integrador faz merge e deploy oficial automaticamente, sem solicitar nova aprovacao operacional. Falha em qualquer gate interrompe somente a publicacao ate correcao forward-only.

### 1.2 Regra executavel de franquia recorrente

Esta e a fonte de verdade para qualquer implementacao de franquia. Nenhuma tela, trigger ou RPC pode criar um calculo paralelo.

1. **Evento de acÃºmulo:** somente um pagamento `confirmed`, com recebivel `available`, gera credito de franquia. Contrato assinado, parcela emitida, promessa de pagamento ou boleto pendente nao geram credito.
2. **Cliente ativo:** o contrato precisa estar `active`, sem cancelamento, estorno ou reembolso na data do recebimento. Pagamento revertido ou cliente cancelado reverte os creditos ainda nao fechados; se ja houve fechamento mensal, abre ajuste negativo auditavel para o proximo ciclo, sem tentar transferencia externa.
3. **Base financeira:** `net_receivable_cents = gross_amount_cents - tax_amount_cents`, calculada pelo recebimento real, nunca pelo valor original do contrato. Desconto, pagamento parcial e imposto alteram a base proporcionalmente.
4. **Formula:** `franchise_accrual_cents = round(net_receivable_cents * 3000 / 10000)`. O arredondamento usa centavos e o ajuste de resto fica no ultimo evento do mes para que a soma mensal seja exata.
5. **Recorrencia:** cada novo recebimento de cliente ativo gera novo credito. Nao existe `recurring_months = 6`, limite de tres pagamentos ou limite artificial de parcelas para franquia.
6. **Unicidade:** uma franquia recebe no maximo um credito por `empresa_id + franchise_user_id + payment_id`. Repetir webhook, RPC ou job retorna o mesmo credito e nunca duplica saldo.
7. **Fechamento mensal:** o periodo e o mes-calendario da competencia do recebimento. O fechamento tira um snapshot de todos os creditos elegiveis, impede alteracao retroativa e cria uma unica pendencia de aprovacao por franquia e mes.
8. **Aprovacao e disponibilidade:** fechamento nao transfere dinheiro. C-Level autorizado aprova ou rejeita; somente o saldo aprovado vira carteira interna elegivel para repasse manual futuro, enquanto todos os efeitos externos estiverem OFF.
9. **Auditoria:** registrar origem (contrato, pagamento, recebivel), aliquota, imposto, base liquida, valor calculado, competencia mensal, ator, aprovador, motivo de ajuste/reversao e estado anterior/posterior.
10. **Historico:** contratos legados sem vendedor/franquia/alocacao nao recebem calculo retroativo automatico. Qualquer regularizacao historica e uma importacao auditada, decidida por C-Level e executada separadamente.

### 1.3 Estrutura minima para suportar a regra

O fluxo de vendedor continua usando o motor V11 em tres recebimentos. A V11 ja possui os registros de franquia `private.eva_franchise_share_entries`, `private.eva_franchise_share_adjustments` e `private.eva_franchise_monthly_closings`; a evolucao deve corrigir e reutilizar esses registros, sem criar uma segunda carteira ou outro motor de comissao:

- Cada recebimento elegivel cria ou atualiza um unico `eva_franchise_share_entry` pela chave empresa/unidade/pagamento, com bruto, imposto, base liquida, aliquota de 30% e valor em centavos.
- `eva_franchise_monthly_closings` permanece o snapshot unico por unidade e competencia; o fechamento mensal apenas agrega creditos elegiveis e ajustes, pede aprovacao e nunca transfere dinheiro.
- Reutilizar `eva_finance_wallet_entries`, `eva_finance_payouts`, auditoria e o fluxo de aprovacao existentes depois do fechamento; nao criar carteira ou pagamento paralelo.
- Estender a regra de base de calculo com receita liquida do recebimento; nao reutilizar `net_profit` para receita liquida.
- Manter o gatilho de vendedor PJ/CLT separado do acumulo de franquia, ambos idempotentes e acionados pelo mesmo recebivel disponivel.

### 1.4 Testes obrigatorios da franquia

- Recebimento confirmado de cliente ativo com imposto gera exatamente 30% da receita liquida uma vez.
- Repeticao do mesmo recebimento nao duplica credito.
- Pagamento parcial gera credito proporcional; pagamento complementar gera apenas a diferenca.
- Estorno/cancelamento antes do fechamento reverte credito; apos fechamento cria ajuste negativo auditavel.
- Cliente inativo ou contrato cancelado nao cria credito novo.
- Fechamento mensal agrega somente creditos elegiveis da competencia e cria uma pendencia unica por franquia.
- Aprovacao mensal disponibiliza carteira interna; nenhuma transferencia, provider call ou fila externa e criada.
- Total mensal de creditos mais ajustes e exatamente igual a 30% da soma de receitas liquidas elegiveis, respeitando arredondamento em centavos.

## 2. Regras nao negociaveis

- Nenhum rollback, restauracao de branch, downgrade de schema ou reimplantacao de versao anterior.
- WhatsApp, e-mail, Salvy e qualquer provider externo permanecem `disabled`.
- `eva.queue_kernel` permanece OFF/fail-closed.
- Nenhuma campanha entra em `running`, nenhuma fila externa e criada e nenhum provider call e permitido.
- `finance_posting` e `sales_commission` podem continuar ON somente para reflexos internos testados.
- Nenhum pagamento bancario, transferencia, Pix externo, cobranca externa, e-mail, mensagem ou sincronizacao de terceiro sera executado nesta release.
- Asaas e o gateway financeiro padrao da EVA nesta fase, limitado a homologacao e testes controlados. O codigo deve usar a integracao existente para modelar cobrancas, webhooks assinados e conciliacao futura, mas `external_calls_enabled` permanece falso em producao e nao pode criar cobranca, transferencia ou provider call real.
- Nenhuma senha, token, chave de VPS ou credencial bancaria sera gravada em tabelas de negocio, logs, metadados ou codigo frontend.
- A EVA e o unico sistema financeiro do produto. "ERP" e "ERP externo" nao aparecem em menu, titulo, texto, rota publica ou fluxo de usuario.
- Componentes tecnicos legados somente podem existir temporariamente em compatibilidade bloqueada, sem chamada externa, ate remocao progressiva validada.

## 3. Base que sera reaproveitada

### 3.1 Banco e comandos existentes

Reutilizar, sem duplicar cadastros:

- `eva_finance_contracts`, `eva_finance_installments`, `eva_finance_payments` e `eva_finance_receivables` para contratos e receber.
- `eva_finance_payables`, despesas, fornecedores, centros, unidades e plano de contas para pagar.
- `eva_finance_commissions`, carteira, payouts e aprovacoes de payout para pessoas e repasses.
- `private.eva_finance_management_entries` como ledger imutavel que alimenta DRE, caixa, orcamento e gestao.
- `eva_finance_audit_events` e auditoria privada como trilha unica de eventos.
- `eva_finance_activate_contract`, `eva_finance_allocate_contract_sale`, `eva_finance_confirm_internal_payment`, `eva_finance_reverse_internal_payment`, `eva_finance_create_expense`, `eva_finance_request_payout`, `eva_finance_review_payout` e `eva_finance_mark_payout_paid_manually` como base dos comandos.
- `eva_finance_command_center`, `eva_management_dre`, `eva_cash_forecast`, `eva_budget_vs_actual`, `eva_finance_centers_summary`, `eva_finance_my_financial_summary`, resumos de unidade, franquia e BI como read models.

### 3.2 Componentes de interface existentes

Reutilizar `PageHeader`, `MetricCard`, `GlassCard`, `StatusBadge`, `ResponsiveDataView`, `SectionTabs`, estados V11 de loading/erro/vazio, `AppLayout`, `…1546 tokens truncated…irmation_key` | Reversao exige chave propria e motivo |

Nenhum agente altera esta matriz durante a entrega. Qualquer novo estado fica para uma release posterior.

### 5.2 Permissoes

- Leitura de Operacao exige `finance.management.read`.
- Acoes exigem capacidades especificas: `finance.receivables.manage`, `finance.payables.manage`, `finance.approvals.review` e as capacidades ja existentes de comissao/payout.
- Criar somente capacidades ausentes; nao criar papel global novo.
- Vendedor le somente suas comissoes e carteira autorizadas.
- Supervisor le sua equipe somente dentro da empresa/unidade autorizada.
- Gestor opera apenas em escopo liberado.
- C-Level pode alternar empresa e aprovar, mas autoaprovacao deve ser bloqueada.
- RLS continua sendo autoridade; frontend apenas melhora experiencia, nunca substitui a politica de banco.

### 5.3 Regras Supabase

- Toda tabela nova em schema exposto usa RLS com politica especifica; preferir nao criar tabela publica nova quando a auditoria existente atender.
- Funcoes privilegiadas fixam `search_path`, validam sessao/capability, revogam `EXECUTE` de `PUBLIC` quando necessario e nao aceitam `anon`.
- Nenhum `SECURITY DEFINER` sera usado para contornar RLS.
- Verificar Data API, grants, views e politicas antes da migration final.
- Gerar migrations somente pelo fluxo oficial do repositorio/CLI depois da iteracao e revisao; jamais editar o historico aplicado.

## 6. Telas, rotas e comportamento

### 6.1 Rotas finais

| Rota                              | Conteudo                                                                   | Usuarios                                               |
| --------------------------------- | -------------------------------------------------------------------------- | ------------------------------------------------------ |
| `/financeiro`                     | Visao consolidada, metricas, prioridades, caixa e alertas                  | Gestor e C-Level; resumo proprio quando aplicavel      |
| `/financeiro/operacao`            | Redireciona para contratos                                                 | Financeiro autorizado                                  |
| `/financeiro/operacao/contratos`  | Contratos, parcelas, cronograma, saldo e historico                         | Financeiro autorizado                                  |
| `/financeiro/operacao/receber`    | Fila de parcelas/recebiveis e registro pendente                            | Financeiro autorizado                                  |
| `/financeiro/operacao/pagar`      | Contas a pagar, despesas e vencimentos                                     | Financeiro autorizado                                  |
| `/financeiro/operacao/aprovacoes` | Caixa unica de decisoes                                                    | Aprovadores autorizados                                |
| `/financeiro/gestao`              | DRE, caixa, orcamento, dividas, centros e unidades em abas                 | Gestor e C-Level                                       |
| `/financeiro/pessoas`             | Minha comissao, equipe, carteira e repasses                                | Vendedor, supervisor e financeiros conforme capacidade |
| `/financeiro/controle`            | Auditoria, permissoes, gates internos e compatibilidade tecnica desativada | C-Level autorizado                                     |

Compatibilidade obrigatoria:

- `/erp` redireciona para `/financeiro/operacao/contratos`.
- A antiga tela de comissoes migra para `/financeiro/pessoas`, sem perda de visao para vendedor/supervisor.
- Rotas V11 de DRE, caixa, orcamento, dividas, centros e unidades redirecionam ou permanecem como abas com URL compativel.
- Remover `ErpPage` do menu e eliminar qualquer link para dominio de terceiro.

### 6.2 Componentes compartilhados

- `FinanceScopeFilters`: empresa, unidade e periodo persistidos na URL e derivados do runtime V11.
- `FinanceOperationTabs`: abas por rota com contadores reais de pendencia.
- `FinanceDataTable` e `FinanceMobileList`: mesma fonte de dados, tabela no desktop e cartoes no celular.
- `FinanceDetailDrawer`: contrato, parcela, recebivel, despesa ou aprovacao sem abrir telas duplicadas.
- `FinanceStatusBadge`, `FinanceAmount`, `FinanceTimeline`, loading, erro e vazio padronizados.
- `ApprovalActionSheet`: aprovar, rejeitar ou reverter com motivo e chave de idempotencia.

### 6.3 Experiencia

- Barra de filtros unica e persistente em todas as cinco areas.
- Priorizar por vencimento, valor, risco, responsavel e status.
- Mostrar calendario de entradas e saidas, pendencias, atrasos e divergencias internas.
- Detalhe lateral abre a origem CRM, anexos seguros, cronograma, eventos e impactos financeiros.
- Desktop usa tabela e drawer; celular usa cartao, resumo expansivel e folha de acao.
- Nenhum JSON bruto ou tela generica de diagnostico substitui uma experiencia operacional.
- Estados vazios explicam a proxima acao sem expor detalhes tecnicos.

## 7. Eliminacao do conceito de ERP

Nesta release:

- Remover do menu, titulos, rotas publicas, links e textos visiveis o termo ERP.
- Substituir por Financeiro EVA, Operacao, Gestao ou Controle conforme contexto.
- Nenhum usuario ve configuracao de provider, outbox externo ou URL de terceiro.
- A antiga integracao CRM fica somente como origem de contrato e historico dentro da EVA.

Depois da release, em migration/PR progressiva separada:

- Inventariar tabelas, workers e arquivos de compatibilidade que carregam nomenclatura legada.
- Remover somente depois de nao haver referencias, backlog, dependencia de dados ou necessidade de auditoria.
- Manter hard-stops ate a remocao completa.

## 8. Divisao multiagente

Todos trabalham em uma branch de release com worktrees isolados. Nenhum agente altera arquivo que pertence a outro sem alinhamento do integrador.

### Mapa de posse de arquivos

| Dono       | Pode alterar                                                                              | Nao pode alterar                                      |
| ---------- | ----------------------------------------------------------------------------------------- | ----------------------------------------------------- |
| Agente A   | `supabase/migrations/**`, testes SQL/pgTAP financeiros e definicoes SQL                   | paginas React, navegacao e workflows                  |
| Agente B   | novas paginas/componentes de `src/pages/v11/finance-operation/**` e testes dessas paginas | `api.ts`, rotas globais, migrations                   |
| Agente C   | novas paginas de Financeiro/Gestao/Pessoas/Controle e componentes exclusivos dessas areas | migrations, `api.ts`, testes globais                  |
| Agente D   | `src/lib/eva/v11/api.ts`, tipos V11, testes globais, CI e documentacao                    | paginas de dominio e migrations                       |
| Integrador | `src/App.tsx`, `src/lib/eva/v11/modules.ts`, `planned-routes.tsx`, merge final e deploy   | alterar logica de dominio de outro agente sem revisar |

Os nomes de diretorio podem seguir o padrao ja usado pelo repositorio; a posse e mais importante que o nome exato. Nao criar arquivos concorrentes em `src/lib/eva/v11/api.ts` ou no roteador.

### Quadro de controle obrigatorio

O integrador mantem, na descricao da PR, uma linha por agente com: `dono`, `objetivo`, `arquivo(s)`, `commit`, `teste executado`, `resultado`, `bloqueio`, `horario`. Nao ha espera silenciosa: bloqueio sem atualizacao por 15 minutos muda de dono ou e decidido pelo integrador.

Formato de entrega de cada agente:

```text
Escopo: <nome>
Arquivos: <lista>
Commit: <sha>
Validacao: <comandos>
Resultado: verde | falhou com causa objetiva
Bloqueio: nenhum | <descricao e evidencia>
```

### Padrao de commits

- `feat(finance-core): ...` para migrations/RPCs/triggers.
- `feat(finance-operation): ...` para Operacao.
- `feat(finance-workspace): ...` para Financeiro, Gestao, Pessoas e Controle.
- `test(finance): ...` para testes.
- `chore(ci): ...` para pipeline, tipos ou guardas.
- `docs(finance): ...` para este manual e evidencia.

Um commit nao mistura migration, pagina de outro dominio e alteracao de CI. Isso permite cherry-pick/revisao sem restaurar nada.

### Agente A - Nucleo financeiro e migrations

**Escopo exclusivo:** migrations, RPCs, triggers, policies e pgTAP.

1. Fazer pre-check dos dados existentes: pagamentos acima de parcela, recebiveis orfaos, comissoes duplicadas e outboxes.
2. Implementar aprovacao central e recebimento pendente.
3. Implementar parcial/idempotencia/reversao atomica.
4. Unificar escritor de comissao e validar gates.
5. Adaptar despesa para aprovacao previa.
6. Corrigir default tecnico legado sem introduzir provider novo.
7. Entregar migrations forward-only e testes de banco.

### Agente B - Operacao financeira

**Escopo exclusivo:** paginas e componentes em `financeiro/operacao`.

1. Criar container de Operacao e abas por rota.
2. Implementar contratos, receber, pagar e aprovacoes com consultas reais tipadas.
3. Implementar drawer, filtros e layout responsivo.
4. Conectar comandos somente apos contrato do Agente A estar revisado.
5. Remover qualquer acao de Pix externo ou chamada de provider do fluxo operacional.

### Agente C - Financeiro, gestao, pessoas e controle

**Escopo exclusivo:** paginas das quatro areas restantes, menu, navegacao e redirecionamentos.

1. Adaptar o Command Center para `/financeiro`.
2. Agrupar DRE, caixa, orcamento, dividas, centros e unidades em Gestao.
3. Migrar comissoes, equipe, carteira e repasses para Pessoas.
4. Criar Controle para auditoria, capacidades e estados internos.
5. Remover menus, rotas e termos visiveis de ERP; preservar URLs antigas com redirect.

### Agente D - Tipos, qualidade e publicacao

**Escopo exclusivo:** tipos gerados/contratos frontend, testes unitarios/E2E, CI, documentacao e release.

1. Atualizar tipos das RPCs e remover casts inseguros.
2. Criar cobertura de rotas, capabilities, responsividade e comandos.
3. Corrigir o guard de CI para que material historico nao invalide a politica atual, removendo/isolando referencias descontinuadas sem reescrever historico Git.
4. Executar format, typecheck, workers, lint, unit/coverage, migrations/pgTAP, build, E2E, Docker, secret scan e dependency audit.
5. Abrir PR unica, acompanhar checks, registrar evidencias e preparar deploy imutavel.
6. Dividir a CI em jobs independentes com cache de dependencias: qualidade, banco/pgTAP, build, E2E, Docker e seguranca. Nenhum job deve esperar lint se puder executar em paralelo.

### Integrador (coordenacao)

1. Congelar o contrato de comandos e consultas antes de unir front e banco.
2. Revisar migrations, RLS, triggers e direitos de execucao.
3. Integrar os quatro recortes por commits pequenos na branch de release.
4. Resolver conflitos somente de forma progressiva; nunca resetar nem restaurar.
5. Fazer smoke de producao e confirmar os gates antes e depois do deploy.

## 9. Ordem de execucao acelerada

### 9.0 Regra de tempo

O objetivo e **6 a 8 horas de calendario de trabalho ativo**, excluindo a espera do GitHub Actions e do deploy. Para caber nesse limite, nenhum agente pode pesquisar alternativas ja decididas na secao 0, criar abstractions novas ou ampliar o escopo. Uma falha deve ser corrigida no modulo responsavel e coberta por um teste; nao iniciar refactor paralelo.

Cada agente entrega commits pequenos a cada 60-90 minutos, com: arquivos alterados, comando de validacao rodado, resultado e pendencia objetiva. O integrador faz merge em janelas fixas, nao espera o fim de todas as frentes.

### 9.0.1 Dados de teste e preflight fixos

Antes de qualquer migration, o Agente A executa consultas somente leitura para produzir quatro contagens: pagamentos acima do saldo, recebiveis sem pagamento valido, comissoes potencialmente duplicadas e itens de outbox executaveis. Resultado diferente de zero exige correcao forward-only no caminho afetado.

Os testes nao usam cliente real. O fixture cria ou reaproveita uma empresa de teste isolada, um contrato, duas parcelas, um solicitante, um aprovador diferente e uma despesa. Os IDs do fixture sao retornados pelo setup e reaproveitados por pgTAP/E2E; nao codificar IDs de producao no frontend ou nos testes.

### 9.0.2 Validacao rapida antes da CI pesada

Todo commit deve rodar apenas os checks do proprio escopo antes de subir:

| Escopo    | Check rapido minimo                                                    |
| --------- | ---------------------------------------------------------------------- |
| Banco     | migration em ambiente de validacao + pgTAP financeiro focado           |
| Operacao  | typecheck do modulo + teste da pagina + responsividade da lista/drawer |
| Workspace | typecheck + teste de rota/capability + capturas desktop/mobile         |
| Qualidade | lint, testes tocados, busca de segredos/termos bloqueados              |

Somente a branch de release roda a bateria completa. Isso evita consumir CI pesada para erro local evidente.

### Hora 0-1: preparacao no GitHub

1. Criar branch unica `feat/eva-finance-v11-unified` a partir da `main` atual.
2. Criar quatro worktrees/PRs de trabalho ou quatro ramas filhas com escopos acima.
3. Registrar este manual na branch como `docs/financeiro-eva-v11-manual-executavel.md`.
4. Rodar inventario de referencias legadas, rotas, gates, migrations e tipos somente para confirmar esta especificacao.
5. Copiar a branch existente de Financeiro V11 somente de forma seletiva: tela Command Center e consultas reais; nunca fazer merge da branch divergente.
6. Fixar o contrato da secao 0.1 antes de qualquer tela de escrita.

### Hora 1-4: execucao paralela inicial

- Agente A implementa e testa banco local/ambiente controlado.
- Agente B construi Operacao usando os contratos acordados e read models existentes.
- Agente C reorganiza rotas, menu e telas de leitura reais.
- Agente D atualiza testes, tipos e pipeline em paralelo.

O Agente B implementa primeiro leitura, filtros, lista e drawer usando os read models existentes. O botao de escrita fica indisponivel ate o Agente A publicar os contratos. Assim nenhum agente fica parado.

### Hora 4-6: integracao funcional

1. Aplicar migrations em ambiente de validacao e executar pgTAP.
2. Ligar o frontend aos comandos de aprovacao ja testados.
3. Executar testes de transacao, RLS e comandos repetidos.
4. Rodar E2E em desktop e celular.
5. Corrigir somente falhas encontradas, sem ampliar escopo.
6. O integrador aplica a lista fixa de redirects e remove a navegacao antiga.

### Hora 6-8: release

1. Executar pipeline completo.
2. Criar PR unica com checklist de gates e evidencia de testes.
3. Quando CI estiver verde, fazer merge conforme politica autorizada.
4. Executar deploy oficial/imutuvel sem reaplicar migrations/Edge Functions ja corretas; aplicar somente migrations desta release depois da revisao.
5. Fazer smoke de producao e registrar SHA, estado do VPS, resultados e gates.

**Estimativa revisada:** 24 a 28 horas-agente em paralelo; 6 a 8 horas de calendario de trabalho ativo, mais eventual espera de CI. Se testes transacionais revelarem dados inconsistentes, pausar somente o comando afetado, corrigir para frente e retestar. Nao encurtar a validacao de transacao, RLS, idempotencia ou gates.

### 9.1 Sequencia de merge obrigatoria

1. Agente A: migrations e pgTAP verdes.
2. Agente D: tipos e contratos de leitura compilando contra a branch de release.
3. Agente B: Operacao conectada aos read models e comandos.
4. Agente C: cinco areas, menu e redirects.
5. Integrador: E2E, seguranca, CI, PR e deploy.

Essa sequencia permite trabalho paralelo, mas impede que UI de escrita seja publicada antes do caminho transacional seguro.

### 9.2 Evidencia visual, contratos e limite de consultas

- Cada nova area entrega uma captura desktop e uma mobile, com dados reais controlados e sem corte/sobreposicao de texto.
- Testes de contrato verificam que todos os campos usados no TypeScript existem no retorno da RPC e que campos de outra empresa nao aparecem.
- Listas de Operacao usam paginacao no banco; nenhuma tela pode buscar todos os contratos, parcelas ou despesas para filtrar no navegador.
- Cada tela reutiliza os componentes definidos na secao 6.2. Novo componente so e aceito se for usado por pelo menos duas areas na mesma entrega.
- O `FinanceScopeFilters` e a fonte unica de empresa, unidade e periodo; nao criar filtros paralelos por pagina.

## 10. Testes obrigatorios

### Banco, RPC e RLS

- Contrato ativo -> parcela -> recebimento parcial -> aprovacao -> saldo correto -> quitacao total.
- Valor acima do saldo devido falha.
- Duas tentativas com a mesma chave geram um unico pagamento e mesmo resultado.
- Mesma chave com payload diferente falha.
- Aprovacao cria exatamente um recebivel, um efeito de caixa/DRE e uma comissao por beneficiario.
- Reversao desfaz recebivel, ledger, comissao e carteira, recalculando a parcela.
- Despesa pendente nao altera DRE/caixa; despesa aprovada altera exatamente uma vez.
- C-Level nao se autoaprova; gestor e vendedor respeitam empresa, unidade e escopo.
- `finance_posting` OFF impede reflexos de ledger; `sales_commission` OFF impede geracao/fechamento de comissao.
- RLS bloqueia leitura e escrita direta indevida; RPCs nao podem ser executadas por `anon`.

### Frontend e E2E

- Todas as rotas finais e redirecionamentos antigos funcionam por URL direta.
- Nenhum menu, titulo, texto ou link visivel usa ERP ou aponta para terceiro.
- Filtros de empresa, unidade e periodo persistem na URL.
- Tabela desktop e cartao mobile mostram os mesmos dados reais.
- Loading, vazio, erro, drawer, aprovar, rejeitar e reverter funcionam de forma acessivel.
- Vendedor, supervisor, gestor e C-Level recebem apenas as areas permitidas.
- Nenhum botao gera payout externo, Pix externo ou provider call.

### Pipeline e seguranca

- Format, typecheck, workers, lint, unitarios com cobertura, migrations, pgTAP, build, E2E, Docker, secret scan e dependency audit verdes.
- Revisar migrations por SQL injection, `SECURITY DEFINER`, search path, grants e RLS.
- Verificar que nao ha credenciais em Git, logs, banco de negocio ou bundle frontend.
- Verificar que o pacote de recuperacao/material historico nao quebra o guard atual; corrigir de modo forward-only, sem reescrever historico.

## 11. Checklist de deploy e smoke

### Antes do deploy

- [ ] SHA da `main`/branch de release registrado.
- [ ] PR unica aprovada e CI completa verde.
- [ ] Migrations revisadas, testadas e ordenadas.
- [ ] `finance_posting` e `sales_commission` confirmados conforme teste interno.
- [ ] WhatsApp, e-mail, Salvy e todas as integracoes externas confirmados `disabled`.
- [ ] `eva.queue_kernel` OFF/fail-closed.
- [ ] Zero campanhas em `running`, zero backlog executavel e zero provider call.

### Depois do deploy

- [ ] Login e SSO funcionam.
- [ ] Smoke das cinco areas para C-Level.
- [ ] Smoke de Pessoas para vendedor e supervisao autorizados.
- [ ] Smoke de filtros, redirecionamento de `/erp`, drawer e leitura real.
- [ ] Smoke de receber/aprovar/reverter somente com dados controlados e sem provider externo.
- [ ] Confirmar filas, outboxes, backlog e guards zerados/bloqueados.
- [ ] Registrar SHA deployado, estado do VPS, checks, migrations e flags em evidencia de release.

### Evidencia final obrigatoria

Registrar em `docs/releases/` ou na descricao final da PR:

| Item       | Evidencia                                                                                                      |
| ---------- | -------------------------------------------------------------------------------------------------------------- |
| Codigo     | SHA da branch, SHA da `main`, link da PR e commits por agente                                                  |
| Banco      | migrations aplicadas, resultado pgTAP e preflight de dados                                                     |
| Qualidade  | links/resultados de format, tipos, lint, unitarios, build, E2E, Docker, scan e audit                           |
| Interface  | capturas desktop/mobile das cinco areas e rotas antigas redirecionadas                                         |
| Producao   | SHA deployado, estado do VPS, login/SSO e smoke por perfil                                                     |
| Seguranca  | estado de `finance_posting`, `sales_commission`, efeitos externos, filas, campanhas, outboxes e provider calls |
| Pendencias | itens explicitamente fora da release, com proxima acao e sem bloqueio oculto                                   |

## 12. Criterios de aceite

A release esta concluida somente quando:

1. A EVA apresenta Financeiro integrado nas cinco areas e nao apresenta ERP como produto.
2. O fluxo interno contrato -> receber -> aprovacao -> caixa/DRE/comissao -> reversao e testado com dados reais controlados.
3. Nao ha duplicidade de recebimento, ledger ou comissao.
4. Permissoes, RLS e capacidades foram testadas por perfil.
5. As telas funcionam no desktop e celular com dados reais, sem JSON tecnico e sem dados ficticios.
6. A CI e o deploy oficial estao verdes e documentados.
7. Todos os efeitos externos, filas e providers obrigatoriamente permanecem desligados.
8. A unica liberacao manual futura possivel e a de efeitos externos, apos decisao operacional explicita e novos testes.

## 13. Instrucao pronta para iniciar os agentes

Usar este texto como cabecalho de toda tarefa de implementacao:

> Implemente somente o seu escopo de posse descrito neste manual. A EVA e o unico sistema financeiro; nao introduza ERP, provider, chamada externa, dado de exemplo ou dependencia nova. Preserve a V11 e evolua somente para frente. Use os contratos da secao 0.1, dados e componentes existentes. Antes de concluir, rode os testes do seu escopo e informe arquivos alterados, comandos executados, resultado e qualquer bloqueio concreto. Nao altere arquivos de outro agente.
