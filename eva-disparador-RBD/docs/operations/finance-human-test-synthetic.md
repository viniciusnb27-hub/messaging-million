# Financeiro — apoio para teste humano sintético

Este pacote define o contrato mínimo de dados para um teste humano de Financeiro. Ele não cria dados em produção, não usa MobiMedical, não chama cobrança, Pix, Asaas, banco ou outro provider.

## Escopo do fixture

O ambiente de homologação cria ou reaproveita exclusivamente a empresa sintética de slug `eva-finance-human-test`, identificada pelo marcador `synthetic_finance_human_test_v1`:

- um solicitante e um aprovador com usuários distintos;
- um contrato; duas parcelas; uma despesa pendente; uma aprovação pendente;
- todos os dados contidos nessa empresa e marcados como sintéticos;
- efeitos externos e chamadas de provider permanecem `false`.

O reset só pode remover registros que tenham simultaneamente o slug e o marcador acima. Caso a identidade do tenant não corresponda exatamente, o processo deve falhar fechado e não apagar nada.

## Smoke por papel

Com o perfil C-Level da empresa sintética, verificar em leitura:

1. `/financeiro/gestao` mostra o resumo sem erro;
2. `/financeiro/operacao/contratos` mostra um contrato;
3. `/financeiro/operacao/receber` mostra duas parcelas;
4. `/financeiro/operacao/pagar` mostra uma despesa pendente;
5. `/financeiro/operacao/aprovacoes` mostra uma aprovação pendente.

O solicitante não aprova a própria solicitação. Um usuário de outra empresa não visualiza nenhuma dessas rotas/dados. Não clicar em nenhuma ação que gere fornecedor, cobrança ou pagamento real.
