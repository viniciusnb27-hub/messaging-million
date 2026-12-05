# Frente 3: financeiro de ponta a ponta (23/10/2026)

Escopo: assinatura PIX MobiMedical (todos os planos), retomada, vencimento, cliente,
webhook e inbox, baixa, ativação, inadimplência, cancelamento, arrependimento,
comissão, BI, datas em São Paulo e cobrança dupla. Em produção, só leitura.

## Como foi testado

- **Sandbox real: não deu.** A homologação (`tvgxoxlpdpwxbndlncdy`) não tem a chave do
  Asaas sandbox. O Vault só guarda `eva_environment_marker`. O banco está em
  `20261023110800` e as edges são de 23/10 03:52, de antes do suporte a sandbox (#655).
  Para rodar no sandbox, o dono precisa fazer duas coisas: criar a conta sandbox e
  guardar a chave no Vault da homologação como `eva_homolog_asaas_sandbox_api_key`
  (`docs/empresa/homologacao.md`, item 3). Depois, rodar o `deploy-homolog` do `main`
  com migrations e functions.
- **Banco real descartável.** Postgres do Supabase (CLI 2.111.0) num dind na VPS, com as
  migrations do repositório do zero e a suíte pgTAP completa (259 arquivos). O dind é
  removido no fim.
- **Edges com o Asaas simulado.** Vitest das edges e adapters de checkout, webhook,
  inbox e assinatura.
- **Produção, só leitura.** MCP `execute_sql` (SELECT), logs das edges, env dos
  containers por nome e versão das edges publicadas.

## Achados e correções (PR desta frente)

| #   | Achado                                                                                                                                                                                                                                                                                                                                                                                                                                                | Gravidade                        | Correção                                                                                                                                                                                                                                                                                                                                                   |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | O plano **Familiar + 1/+2 pessoas** não consegue pagar. Em prod, a flag `eva.patient_plan_family_extra` está ligada e os termos FAMILY_PLUS_1/2 estão aprovados. Mas a edge `eva-patient-plan-checkout` (v25) só aceita INDIVIDUAL/DUAL/FAMILY/COMPANY_1-4 e no máximo 3 dependentes: o zod responde 400 antes de chegar ao banco.                                                                                                                    | Bloqueante para vender Familiar+ | A edge aceita FAMILY_PLUS_1/2 com até 4 dependentes. O banco continua conferindo a flag, o preço e as vagas. Teste vitest.                                                                                                                                                                                                                                 |
| 2   | **Renovação paga antes do vencimento.** Dois gatilhos BEFORE INSERT em `eva_clinic_entitlements` disputam a janela de acesso. `eva_finance_received_monthly_pa_window`, das vendas avulsas, usa recebido + 1 mês. Ele limitava `eva_patient_plan_period_entitlement`, que deveria usar vencimento até o próximo vencimento. Resultado: quem paga o PIX do mês seguinte adiantado ganha poucas horas de acesso, depois fica ATRASADO e a LSX suspende. | Crítico (primeira renovação)     | Migration `20261024220000`: o período da assinatura define a janela (vencimento até `coverage_until`, em São Paulo).                                                                                                                                                                                                                                       |
| 3   | Uma cobrança paga **mais de 1 mês antes** do vencimento violava `eva_clinic_entitlements_check`. Esse erro abortava o lote inteiro do `eva_finance_asaas_payment_inbox_process`, e o mesmo evento voltava primeiro em toda execução: a baixa parava para **todos** os clientes.                                                                                                                                                                       | Crítico                          | Coberto pela correção 2. Além disso, cada evento agora roda em subtransação: um erro de dados desfaz só aquele evento, que volta à fila com a tentativa contada, e o lote segue. Depois de 5 tentativas o evento vira HELD `processing_failed_<SQLSTATE>`. Erros de transação (40, 53, 54, 55, 57, 58, XX) continuam abortando o lote para nova tentativa. |
| 4   | **Dependentes** não recebiam a renovação paga adiantada. A projeção copia só os direitos atuais do titular, e um direito futuro não é atual.                                                                                                                                                                                                                                                                                                          | Crítico (Duplo/Familiar/Empresa) | Na mesma migration, `eva_patient_plan_project_contract` copia o direito futuro de um período RECEIVED.                                                                                                                                                                                                                                                     |
| 5   | **"Hoje" em UTC** (o banco roda em UTC) entre 21h e 0h de São Paulo. A parcela 1 e o PIX venciam amanhã, e quem acabou de pagar aparecia ATRASADO até 0h. O vendedor não conseguia escolher hoje como vencimento (`sale_due_date_invalid`). `starts_at`, as regras de comissão e franquia e as datas contábeis de fallback também usavam o dia UTC.                                                                                                   | Alto                             | Migration `20261024220100`: `current_date` vira a data de São Paulo em 10 funções, com a contagem conferida em cada uma.                                                                                                                                                                                                                                   |
| 6   | **Webhook em prod:** o `asaas-webhook` respondeu 503 dezesseis vezes seguidas em 23/10, das 18:08 às 20:53 UTC (`asaas_webhook_config_invalid reason=json`, secret de conexões malformado). Desde o deploy das ~20:56 UTC, responde 200/401 normalmente. O Asaas interrompe a fila depois de 15 falhas seguidas.                                                                                                                                      | Alto (operacional)               | Sem código. O **dono confere no painel do Asaas se a fila está pausada** e reativa.                                                                                                                                                                                                                                                                        |

Produção não tem nenhum período de assinatura (1 assinatura FAILED, de 23/10). As
correções 2 a 4 não reescrevem dados.

## Cobertura nova (pgTAP)

- `eva_patient_monthly_subscription_lifecycle`: cobrança apagada (PAYMENT_DELETED)
  cancela só o próprio período, sem lançar dinheiro e sem tirar a cobertura paga.
  Chargeback marca o período como terminal, e um RECEIVED depois do chargeback não
  ressuscita o período nem lança o dinheiro duas vezes. Renovação adiantada cobre o
  ciclo inteiro do titular e do dependente. Um ciclo pago 3 meses antes não derruba
  o lote.
- `eva_finance_asaas_inbox_poison_isolation` (novo): evento com erro volta à fila
  sozinho, o resto do lote segue, vira HELD depois de 5 tentativas, e deadlock
  continua abortando.
- `eva_finance_sao_paulo_today` (novo): nenhuma das 10 funções lê `current_date`.
- `eva_patient_finance_scoped_activation` (ajustado): uma falha forçada não propaga
  mais. O evento fica PENDING_PROCESSING com 1 tentativa e é processado na rodada
  seguinte. O teste "same durable event safely resumes" continua igual.
- `eva_patient_clinical_financial_sync` (ajustado): o início do período é 00:00 de
  São Paulo.

## Conferido e sem defeito

- **Retomada idempotente.** O POST do Asaas só acontece depois de buscar por
  `externalReference`. UNKNOWN nunca refaz POST. Clique duplo fica IN_PROGRESS.
  FAILED só existe quando nada chegou ao Asaas.
- **Um contrato por titular.** Outra chave de navegador devolve o mesmo contrato.
  Outro plano dá `patient_plan_existing_contract_review_required`. Venda do vendedor
  do mesmo produto dá `patient_plan_existing_coverage`. Não há segunda assinatura.
- **Webhook.** Responde 200 a evento duplicado e a evento não suportado (sem pausar a
  fila). OVERDUE deixa ATRASADO. CONFIRMED não dá acesso; só RECEIVED dá. OVERDUE
  atrasado não desfaz um RECEIVED. Estorno reverte receita, comissão e repasse.
  Pagamento depois do cancelamento fica HELD e abre pendência de reembolso para o
  C-Level.
- **Cancelamento.** Multa de fidelidade, arrependimento de 7 dias (flag ligada em
  prod: acesso termina na hora e abre pendência de reembolso), retentativa da multa
  (flag desligada) e comissão (multa não paga comissão ao vendedor): suítes verdes.
- **Suíte pgTAP completa** no Postgres descartável, com todas as migrations aplicadas do zero: 259 arquivos e 7385 testes PASS.

## Produção (só leitura) em 23/10

- Ofertas e termos: 9 termos aprovados (INDIVIDUAL 39,90 / 203; DUAL 59,90 / 204;
  FAMILY 89,90 / 206; FAMILY_PLUS_1 108,90 / 206; FAMILY_PLUS_2 127,90 / 206;
  COMPANY_1-4 39,90 por vida / 203), cada um ligado a uma oferta ativa com
  `sale_approval`. "P.A. Familiar 99,90" está inativa e sem termo (correto).
- Flags: `eva.patient_plan_family_extra` e `_lsx` ligadas para a MobiMedical;
  `eva.patient_plan_withdrawal_period` ligada; `eva.patient_plan_change`,
  `_dependent_remove` e `eva.contract_fine_collection_retries` desligadas.
- Containers web e scheduler em `f09a9c0c` com `EVA_ASAAS_ENVIRONMENT=production`,
  `EVA_ASAAS_CHECKOUT_ENABLED=true`, `EVA_ASAAS_INBOX_WORKER_ENABLED=true`,
  `EVA_CLINIC_REAL_EFFECTS=1`, `EVA_CLINIC_FINANCIAL_SYNC_ENABLED=true` e
  `EVA_CLINIC_SUSPENSION_MODE=provider_toggle`. As chaves `EVA_ASAAS_*` e
  `EVA_CLINIC_*` aparecem por nome no `runtime.env` e no `scheduler.env`. Valores não
  foram lidos.
- Inbox do Asaas com 0 linhas no total e nenhum período de assinatura. A
  `asaas-payment-inbox-worker` responde 200. Teve 164 respostas 503 desde 22/10 23:45
  UTC; a última foi às 20:54 UTC de 23/10, pela mesma causa do achado 6.

## Passo a passo para testar no Asaas sandbox (homologação)

Situação em 23/10, 23h: a chave sandbox já está no Vault da homologação como
`eva_homolog_asaas_sandbox_api_key`. O banco de lá continua em `20261023110800`.
Faça na ordem:

1. **GitHub → ambiente `staging`** (dono): crie os secrets do `deploy-homolog`:
   `SUPABASE_HOMOLOG_PROJECT_REF` (= `tvgxoxlpdpwxbndlncdy`), `SUPABASE_ACCESS_TOKEN`,
   `SUPABASE_HOMOLOG_DB_PASSWORD`, `SUPABASE_HOMOLOG_DB_URL` e
   `EVA_HOMOLOG_SEED_PASSWORD`. Para o web também: `VPS_*`.
2. **Actions → deploy-homolog**: SHA do `main` com este PR já mesclado, com
   `aplicar_migrations`, `publicar_functions` e `recarregar_seed` marcados.
3. **Vault da homologação**: as edges leem a chave pela RPC
   `eva_finance_asaas_runtime_secret`, que procura o nome `eva_asaas_api_key`. O
   secret `production` só vale para `$aact_prod_`. Crie também `eva_asaas_api_key`
   com o **mesmo valor sandbox**. Esse nome existe só neste projeto; a produção não é
   tocada.
4. **Asaas sandbox → Integrações → Webhooks**: crie o webhook para
   `https://tvgxoxlpdpwxbndlncdy.supabase.co/functions/v1/asaas-webhook`, com token
   próprio e os eventos de cobrança (PAYMENT\_\*).
5. **Secrets das Edge Functions da homologação** (`supabase secrets set --project-ref tvgxoxlpdpwxbndlncdy`):
   - `EVA_ASAAS_ENVIRONMENT=sandbox`
   - `EVA_ASAAS_WEBHOOK_CONNECTIONS=[{"token":"<token do passo 4>","empresaId":"8669ed16-61bf-41e1-a95a-35d27ea2972e","accountRef":"homolog-asaas-sandbox","environment":"sandbox","enabled":true}]`
   - `EVA_ASAAS_CHECKOUT_ENABLED=true`
   - `EVA_ASAAS_CHECKOUT_AUTHORIZATIONS=[{"empresaId":"8669ed16-61bf-41e1-a95a-35d27ea2972e","productCode":"MOBIMEDICAL","enabled":true}]`
6. **SQL editor da homologação** (dono do banco): libere o link
   `sandbox.asaas.com` para essa conta com
   `insert into private.eva_finance_asaas_sandbox_accounts(account_ref) values (homolog-asaas-sandbox);`
7. **Worker do inbox**: chame `asaas-payment-inbox-worker` à mão (ou pelo scheduler
   de homologação) com o segredo interno do worker da homologação.

Roteiro: escolher cada plano no portal de homologação (INDIVIDUAL, DUAL, FAMILY,
FAMILY_PLUS_1/2 com a flag ligada, COMPANY_1-4); pagar no sandbox ("Confirmar
recebimento"); conferir RECEIVED no inbox, ativação e dependentes. Depois: vencer uma
cobrança (OVERDUE), estornar (REFUNDED), apagar (DELETED), cancelar com multa e
desistir em até 7 dias.

## Pendências (fora deste PR)

- **Sandbox na homologação:** chave no Vault e deploy do `main` (dono).
- **Cliente com CPF duplicado no Asaas** (`ambiguous_customer`): sessão hotfix-pix.
- **Chargeback** fica só registrado, sem reverter receita nem comissão. Em PIX não
  existe chargeback; o MED do PIX chega como estorno, que já reverte.
- **Contrato em rascunho do plano errado:** o paciente não consegue trocar sozinho
  (`existing_contract_review_required`). A equipe precisa cancelar o rascunho.
- **`eva_finance_contract_receivables_inbox_process`** (multas e pós-pago) tem o mesmo
  padrão de lote sem isolamento por evento.
- **Edge `eva-patient-plan-checkout`:** precisa ser republicada para o achado 1. As
  migrations `20261024220000` e `20261024220100` entram pelo trem.
