# EVA Flow — Celomar: contratos compartilhados entre as frentes

Este documento é a fonte única dos contratos usados pelas 10 frentes paralelas
que preparam o EVA Flow para o cliente Celomar (revenda, venda parcelada e
locação de veículos). Toda frente segue estes nomes e formatos. Mudança de
contrato só com aviso ao coordenador.

## 1. Escolha do gateway de pagamento

Cada organização (parceiro) escolhe o gateway: `ASAAS` ou `PAGLOG`.

- Valor inicial vem do tenant JSON: `payments.gateway` (opcional, padrão `PAGLOG`
  para compatibilidade; o Celomar usa `ASAAS`).
- Valor efetivo fica no banco, em `public.organization_payment_settings`, e o
  administrador do parceiro troca pela tela de Integrações.

### Tabela `public.organization_payment_settings` (frente 3, migration `202610170001`)

| coluna                   | tipo        | regra                                       |
| ------------------------ | ----------- | ------------------------------------------- |
| organization_id          | uuid pk     | fk `organizations(id)`                      |
| gateway                  | text        | `ASAAS` ou `PAGLOG`, padrão `ASAAS`         |
| asaas_environment        | text        | `SANDBOX` ou `PRODUCTION`, padrão `SANDBOX` |
| asaas_key_configured     | boolean     | padrão false                                |
| asaas_webhook_configured | boolean     | padrão false                                |
| updated_at               | timestamptz |                                             |
| updated_by               | uuid        |                                             |

RLS: leitura por membros da organização; escrita só pelos comandos abaixo.

### Segredos do Asaas

- Chave por parceiro no Supabase Vault com nome `flow_asaas_api_key:<organization_id>`.
- Token do webhook por parceiro: `flow_asaas_webhook_token:<organization_id>`.
- Fallback de desenvolvimento e testes: variáveis de ambiente das Edge Functions
  `ASAAS_API_KEY`, `ASAAS_ENVIRONMENT` (`SANDBOX`|`PRODUCTION`) e `ASAAS_WEBHOOK_TOKEN`.
  Usadas quando o parceiro ainda não cadastrou a própria chave.
- Nenhuma chave aparece em código, teste, log, resposta de API ou commit.

### Funções SQL (frente 3)

- `public.command_set_payment_gateway(input jsonb)`:
  `{organizationId, gateway, asaasEnvironment}`. Só administrador do parceiro.
- `public.command_store_asaas_credentials(input jsonb)`:
  `{organizationId, apiKey, webhookToken?}`. Grava no Vault, marca
  `asaas_key_configured`, nunca devolve a chave.
- `app.payment_gateway_for(target_organization_id uuid) returns jsonb`:
  `{gateway, asaasEnvironment, asaasKeyConfigured}`. Só `service_role`.
- `app.asaas_credentials_for(target_organization_id uuid) returns jsonb`:
  `{apiKey, webhookToken, environment}` ou `null` quando não há chave no Vault.
  Só `service_role`.
- View `public.app_payment_settings` para a tela, sem segredos.
- A constraint de `provider` em integrações passa a aceitar `ASAAS`.

### Cliente Asaas para Edge Functions (frente 1)

Arquivo `supabase/functions/_shared/asaas-client.ts` (Deno, só `fetch`):

```ts
export type AsaasEnvironment = "SANDBOX" | "PRODUCTION";
export interface AsaasCredentials {
  apiKey: string;
  environment: AsaasEnvironment;
  webhookToken?: string;
}
export function asaasBaseUrl(environment: AsaasEnvironment): string;
// SANDBOX    -> https://api-sandbox.asaas.com/v3
// PRODUCTION -> https://api.asaas.com/v3
export class AsaasClient {
  constructor(credentials: AsaasCredentials, fetchImpl?: typeof fetch);
  findOrCreateCustomer(input: {
    name: string;
    cpfCnpj: string;
    email?: string;
    mobilePhone?: string;
    externalReference: string;
  }): Promise<{ id: string }>;
  createPayment(input: {
    customer: string;
    billingType: "PIX" | "BOLETO" | "UNDEFINED";
    valueCents: bigint; // convertido para reais só dentro do cliente
    dueDate: string; // yyyy-mm-dd
    description: string;
    externalReference: string; // ver convenção abaixo
    fineBasisPoints?: number; // multa  -> fine.value (%)
    interestMonthlyBasisPoints?: number; // mora -> interest.value (% a.m.)
    discountBasisPoints?: number;
    discountDueDateLimitDays?: number;
    idempotencyKey: string;
  }): Promise<AsaasPayment>;
  getPayment(id: string): Promise<AsaasPayment>;
  getPixQrCode(
    id: string,
  ): Promise<{ encodedImage: string; payload: string; expirationDate: string }>;
  getBoletoIdentificationField(
    id: string,
  ): Promise<{ identificationField: string; barCode: string }>;
  cancelPayment(id: string): Promise<void>;
}
```

Convenção de `externalReference`: `flow:<organization_id>:<receivable_installment_id>`.
O webhook usa essa referência para achar a parcela.

### Roteamento (frente 4)

Arquivo `supabase/functions/_shared/payment-gateway.ts`:
`resolvePaymentGateway(serviceClient, organizationId)` devolve
`{ gateway: "ASAAS" | "PAGLOG", asaas?: AsaasCredentials }`, usando Vault e,
na falta, o fallback de ambiente.

## 2. Juros e taxas definidos no cadastro da cobrança

Contrato TypeScript: `packages/domain/src/financing.ts` (`ChargeTerms`,
`buildInstallmentSchedule`, `calculateLateCharges`). Já está na base.

Campos aceitos pela Edge Function `asset-operations` nas ações
`create-vehicle-sale`, `create-vehicle-rental`, `create-property-lease`,
`create-property-lease-bundle` e `create-charge`:

| campo                             | significado                                                  |
| --------------------------------- | ------------------------------------------------------------ |
| `financingMonthlyRateBasisPoints` | juros do parcelamento ao mês. 199 = 1,99% a.m. 0 = sem juros |
| `amortizationMethod`              | `PRICE` com juros, `LINEAR` sem juros                        |
| `lateFeeBasisPoints`              | multa única por atraso. 200 = 2%                             |
| `lateInterestMonthlyBasisPoints`  | juros de mora ao mês, pro rata die. 100 = 1% a.m.            |
| `graceDays`                       | carência em dias antes de multa e mora                       |
| `earlyPaymentDiscountBasisPoints` | desconto até o vencimento                                    |

Regras:

- Os termos são gravados como snapshot no plano de recebíveis no momento do
  cadastro e não mudam depois. Renegociação cria novo plano.
- O SQL gera o mesmo cronograma de `buildInstallmentSchedule` e a mesma
  multa e mora de `calculateLateCharges`. Golden tests garantem a paridade.
- Locação usa juros de parcelamento 0. Multa, mora e carência valem para todos.
- Ao emitir cobrança no Asaas, multa e mora vão nos campos nativos `fine` e
  `interest` do Asaas.

### Schema dos termos no plano (frente 6, migration `202610170003`)

- `receivable_plans.early_discount_basis_points` foi renomeada para
  `early_payment_discount_basis_points` (nome do contrato).
- Colunas novas no plano: `financing_monthly_rate_basis_points`,
  `amortization_method` (`PRICE`|`LINEAR`), `late_interest_monthly_basis_points`,
  `late_interest_mode` e `charge_terms_locked_at`.
- `late_interest_mode`: `MONTHLY_PRO_RATA` (multa única + mora mensal pro rata
  die, `daily_interest_basis_points = 0`) em todo plano novo; `DAILY_SIMPLE` só
  em planos legados (`late_interest_monthly_basis_points = 0`). A constraint
  `receivable_plans_late_interest_mode_consistency` garante a combinação.
- `charge_terms_locked_at` preenchido = termos imutáveis (trigger
  `receivable_plans_charge_terms_guard`). Para mudar, renegocie.
- Parcelas: `principal_cents` + `interest_cents` = `original_amount_cents`
  (constraint `receivable_installments_principal_interest_sum`).
- Comandos novos leem os termos com `app.resolve_charge_terms`, e a emissão
  confere os campos enviados com `app.assert_charge_terms_match_plan`.

## 2.1 Cobrança avulsa, quitação antecipada e renegociação

Frente 11 (migration `202610170011`) e costura da frente 22 (migration
`202610170019`). Comandos: `command_create_standalone_charge`,
`command_quote_early_payoff`, `command_execute_early_payoff`,
`command_cancel_early_payoff` e `command_renegotiate_agreement`, chamados pela
Edge Function `receivable-operations`.

### Novidades em `public.receivable_plans`

| coluna / regra     | significado                                                                                                                                |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `agreement_id`     | passa a aceitar nulo, só em `STANDALONE_CHARGE`; venda e locação continuam exigindo contrato                                               |
| `schedule_type`    | ganha `STANDALONE_CHARGE` (cobrança avulsa: multa de trânsito, avaria, taxa etc.)                                                          |
| `status`           | ganha `RENEGOTIATED` (plano substituído por renegociação, mantido no histórico)                                                            |
| `asset_id`         | veículo ou imóvel da cobrança avulsa; herda o do contrato quando há contrato                                                               |
| `charge_category`  | obrigatório em `STANDALONE_CHARGE`: `TRAFFIC_FINE`, `DAMAGE`, `TRANSFER_FEE`, `DOCUMENTATION`, `MAINTENANCE`, `DEPOSIT` ou `OTHER`         |
| `description`      | obrigatório em `STANDALONE_CHARGE` (3 a 500 caracteres); aparece na fatura e no portal                                                     |
| `previous_plan_id` | plano anterior, quando o plano nasceu de uma renegociação                                                                                  |
| unicidade          | `unique (agreement_id)` virou o índice parcial `receivable_plans_current_agreement_unique`: um plano vigente por contrato, fora as avulsas |

### Novidades em `public.receivable_installments`

| coluna             | significado                                                                                    |
| ------------------ | ---------------------------------------------------------------------------------------------- |
| `installment_kind` | `REGULAR` (padrão) ou `EARLY_PAYOFF` (parcela única da quitação antecipada, no valor presente) |
| `operation_id`     | operação em `public.receivable_operations` que criou ou substituiu a parcela                   |

`public.receivable_operations` guarda o histórico imutável (`STANDALONE_CHARGE`,
`EARLY_PAYOFF`, `EARLY_PAYOFF_CANCELLATION`, `RENEGOTIATION`).

### Regras

- Planos criados por esses comandos seguem a seção 2: `MONTHLY_PRO_RATA`,
  `daily_interest_basis_points = 0`, `charge_terms_locked_at` preenchido e
  parcelas com principal + juros = valor original (inclusive `EARLY_PAYOFF` e
  avulsas). `dailyInterestBasisPoints` é recusado. Cobrança avulsa não tem juros
  de parcelamento; a renegociação só aceita juros de parcelamento em venda.
- Módulo: planos e parcelas usam o guard `app.guard_receivable_module_write` e a
  policy restritiva `receivable_plans_vertical_module_scope`. Venda, locação de
  veículo e locação de imóvel exigem os mesmos módulos de antes;
  `STANDALONE_CHARGE` exige `receivable_schedules`.
- Emissão: `create-charge` (`command_create_asset_charge`) aceita parcela de
  plano `STANDALONE_CHARGE` sem contrato (ou com contrato em qualquer status) e
  mantém a checagem dos termos. O item da fatura usa `GENERIC_RECEIVABLE`. A
  parcela `EARLY_PAYOFF` é emitida como "quitação antecipada".
- `app.calculate_receivable_amount` não aplica desconto de antecipação em
  parcela `EARLY_PAYOFF`: o valor presente já é o desconto.
- Portal de segunda via: `app_public_receivable_directory` (e
  `app_public_payment_directory_v2`) lista as parcelas avulsas com
  `agreement_type = 'STANDALONE_CHARGE'`, `agreement_number` do contrato ou, sem
  contrato, o número da operação, e `asset_name` com a descrição da cobrança. As
  parcelas `EARLY_PAYOFF` aparecem como as demais parcelas do contrato.

## 3. Divisão de arquivos por frente

Cada frente só edita os arquivos da sua linha. Precisa mexer em outro? Avise o
coordenador em vez de editar.

| frente                       | arquivos                                                                                                                                                                                                                        |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1 cliente Asaas              | `supabase/functions/_shared/asaas-client.ts` e testes; `packages/integrations/src/asaas-provider.ts`, testes, export em `packages/integrations/src/index.ts`                                                                    |
| 2 webhook Asaas              | `supabase/functions/asaas-webhook/**`; `supabase/functions/_shared/asaas-webhook.ts`; `supabase/functions/_shared/http.ts`; `supabase/functions/integration-worker/index.ts`; migration `202610170002_*`; testes pgTAP próprios |
| 3 escolha de gateway         | migration `202610170001_*`; testes pgTAP próprios; `packages/tenant-config/**`                                                                                                                                                  |
| 4 roteamento de cobrança     | `supabase/functions/_shared/payment-gateway.ts`; `supabase/functions/outbox-worker/index.ts`; `supabase/functions/public-payment-portal/index.ts`; migration `202610170004_*` se precisar                                       |
| 5 tela do gateway            | `apps/web/src/pages/IntegrationsPage.tsx`; `apps/web/src/pages/SettingsPage.tsx`; `apps/web/src/lib/payment-settings.ts`; `apps/web/src/components/payments/**`                                                                 |
| 6 juros no backend           | migration `202610170003_*`; `supabase/functions/asset-operations/index.ts`; `config/golden-tests/financing-*.json`; testes pgTAP próprios; `packages/domain/src/financing.ts` só para correção combinada                        |
| 7 juros na tela              | `apps/web/src/pages/AssetOperationPage.tsx`; `apps/web/src/lib/asset-operations.ts`; `apps/web/src/components/financing/**`                                                                                                     |
| 8 status em português        | `apps/web/src/lib/status-labels.ts` e as demais páginas de listagem em `apps/web/src/pages/**`, exceto as das frentes 5 e 7                                                                                                     |
| 9 tenant Celomar e ambientes | `tenants/**`; `config/tenants/**`; `config/celomar/**`; `deploy/**`; `supabase/config.toml`; `scripts/supabase-*.sh`; `docs/29_*`                                                                                               |
| 10 validação e CI            | `package.json`, `pnpm-lock.yaml`, configs de lint, tsconfig e vitest na raiz do produto; `.github/workflows/flow-*.yml` na raiz do repositório; `scripts/flow-verify.sh`                                                        |

Caminhos relativos a `products/super-gestor/`, exceto o workflow do GitHub.

## 4. Entrega

- Cada frente trabalha no próprio worktree e branch, commita lá e não faz push
  nem abre PR. O coordenador junta tudo num branch de integração e abre um PR único.
- Toda frente roda lint, typecheck e testes do que tocou antes de terminar.
- Ao terminar, a frente resume o que fez, o que não conseguiu validar e
  qualquer contrato que precisou ajustar.
