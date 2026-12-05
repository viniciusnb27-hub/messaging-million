# MobiMedical: contrato de conexão financeira

Data: 2026-09-04. Base inspecionada: `6c715213faa63392cfcd6cf24aa73624351c7074`.
Escopo: evidência local e especificação para implementação. Nenhuma API, banco ou produção foi acessado. Este documento não autoriza ativação, preço, estorno ou liberação automática de benefícios.

## Autoridade existente — EXISTING_REUSE

### Atualização de implementação local — recepção financeira

Implementados nesta lane, sem publicação:

- `supabase/functions/_shared/asaas-payment-event.ts`: normalizador estrito do evento para DTO mínimo, valores em centavos sem arredondamento e sem propagar cliente/CPF/cartão/payload bruto.
- `supabase/functions/_shared/asaas-event-inbox.ts`: consumidor real do normalizador e da nova RPC `eva_finance_asaas_event_receive`; contexto de empresa/conta vem do servidor, nunca do webhook. Recibo validado é somente `PENDING_PROCESSING`, não pagamento contabilizado.
- `supabase/migrations/20260905005132_eva_finance_asaas_event_inbox.sql`: inbox privada, RLS sem acesso direto dos clientes/serviço, RPC apenas service-role, dedupe por conta/evento e rejeição de conteúdo divergente ou troca de empresa. O nome foi gerado pelo CLI Supabase 2.116.0; nenhuma migration histórica foi alterada.

**Limite de conexão:** normalizador → helper → RPC/inbox estão implementados para validação local. Não existe ainda nesta entrega um endpoint público autenticado nem worker de contabilização/benefício. A inbox só aceita estado pendente; a etapa seguinte deve estender seu processamento por migration forward. Não cadastrar URL de webhook nem declarar checkout financeiro pronto com estes componentes isolados.

Pré-requisito do endpoint futuro: validar `asaas-access-token` pelo segredo do cofre e resolver uma conexão canônica com empresa, conta e ambiente (sandbox/produção) antes de chamar o helper. `accountRef` deve identificar essa conexão estável, nunca um valor indicado pelo remetente. Não foram criados segredos, tokens, contas, URLs públicas ou configurações reais.

A documentação oficial diferencia [PAYMENT_CONFIRMED de PAYMENT_RECEIVED](https://docs.asaas.com/docs/payment-events): confirmação não significa saldo disponível. A [autenticação do webhook](https://docs.asaas.com/docs/webhooks-3) usa o token configurado no header. Essas informações descrevem o provider, mas não aprovam a política de benefícios MobiMedical.

### Decisões ainda necessárias antes de benefício automático

Busca na base não encontrou política runtime ligando pagamento a quota/validade por plano. A autoridade `docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml` permanece `runtime_eligible:false`, e as transições de pagamento/inadimplência são decisões abertas. A seção 14 do handoff manda bloquear quando faltar política oficial.

Portanto, não foi escolhido arbitrariamente CONFIRMED ou RECEIVED para conceder acesso, não foi transformado preço de referência em catálogo ativo e não foi usado o recibo interno para simular pagamento Asaas. Próximo trabalho: conexão de conta autenticada e correlação cobrança/parcela; processamento transacional no livro canônico; política versionada e aprovada; aplicação idempotente e consumo de benefícios. Taxas do provider não devem ser confundidas com tributos nem mudar comissões sem política financeira compatível.

O livro financeiro continua sendo `public.eva_finance_*`. Uma intenção LSX ou sessão comercial pode correlacionar o fluxo, mas não substitui pagamentos e recebíveis canônicos.

| Tabela                         | Campos relevantes já definidos                                                                                                                                  | Fonte                                                                         |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| `eva_finance_contracts`        | `id, empresa_id, customer_id, offer_id, source_lead_id, seller_user_id, contract_number, status, gross_amount_cents, currency, billing_interval, payment_terms` | `supabase/migrations/20260808160145_eva_v11_management_domains.sql:60`        |
| `eva_finance_installments`     | `id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, external_charge_id`                                                           | mesma migration, linha 97                                                     |
| `eva_finance_payments`         | `id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at, raw_event_id, confirmation_key`                                  | mesma migration, linha 116                                                    |
| `eva_finance_receivables`      | `id, empresa_id, payment_id, gross_amount_cents, tax_amount_cents, net_amount_cents, status, available_at, source_contract_id`                                  | mesma migration, linha 140                                                    |
| `eva_clinic_entitlements`      | benefício clínico por empresa/produto/cliente                                                                                                                   | `supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql:44` |
| `eva_clinic_provider_bindings` | vínculo do cliente ao provider                                                                                                                                  | mesma migration, linha 65                                                     |

Restrições existentes relevantes: parcela única por `(contract_id, installment_number)`; pagamento único por `(empresa_id, provider, provider_payment_id)`; recebível único por `payment_id`. As tabelas acima são extraídas do SQL versionado, não de introspecção de banco. O conjunto final de migrations deve ser aplicado e validado em fixture isolada antes de afirmar compatibilidade executável.

### RPCs reais e seus limites

```sql
public.eva_finance_activate_contract(p_contract_id uuid, p_reason text)
  returns public.eva_finance_contracts

private.eva_finance_apply_internal_receipt(
  p_empresa_id uuid, p_installment_id uuid, p_confirmation_key text,
  p_amount_cents bigint, p_paid_at timestamptz, p_reason text
) returns uuid

public.eva_finance_submit_internal_receipt(
  p_empresa_id uuid, p_installment_id uuid, p_amount_cents bigint,
  p_paid_at timestamptz, p_confirmation_key text, p_reason text,
  p_evidence_ref text default null
) returns jsonb

public.eva_finance_confirm_internal_payment(
  p_empresa_id uuid, p_installment_id uuid, p_confirmation_key text,
  p_amount_cents bigint, p_paid_at timestamptz default now(),
  p_reason text default null
) returns public.eva_finance_payments

public.eva_finance_reverse_internal_payment(p_payment_id uuid, p_reason text)
  returns public.eva_finance_payments

public.eva_finance_can_operate_asaas(p_empresa_id uuid) returns boolean

public.eva_finance_activate_asaas_receivables(
  p_empresa_id uuid, p_connection_verified_at timestamptz default now()
)
```

`activate_contract` exige C-Level, contrato draft, justificativa e ao menos uma parcela: `20260801194934_eva_finance_operator_workflow.sql:51`.

As funções de recibo estão em `20260809193000_eva_finance_v11_unified_core.sql:468`, `:551`, `:819` e `:840`. O aplicador bloqueia a parcela com `FOR UPDATE`, verifica saldo e idempotência, grava pagamento **com `provider='internal_eva'`**, atualiza parcela e cria recebível. Reaproveitar as autoridades e invariantes, sem chamar esse recibo interno para registrar dinheiro Asaas. A reversão também exige `internal_eva` e C-Level.

`eva_finance_can_operate_asaas` retorna literalmente `false` (`:891`). `activate_asaas_receivables` lança erro de política (`:921–948`); seu retorno preserva o tipo histórico `eva_finance_gateway_configs` ou `eva_finance_settings` conforme o banco. Não alterar retorno nem habilitar essas funções como atalho nesta etapa.

Benefício administrativo existente:

```sql
public.eva_clinic_entitlement_upsert(
  p_empresa_id uuid, p_product_id uuid, p_client_id uuid,
  p_entitlement_type text, p_status text default 'ACTIVE',
  p_remaining_uses integer default null,
  p_valid_until timestamptz default null,
  p_source_ref text default null, p_metadata jsonb default '{}'::jsonb,
  p_id uuid default null
) returns jsonb
```

Fonte: `20260818191500_eva_client_clinic_operating_model.sql:281`. Exige `org.manage` com `auth.uid()`, emite `eva_command_submit` e devolve comando/benefício. Não é hoje uma RPC de aplicação automática por webhook. O vínculo transacional entre pagamento e benefício ainda precisa de contrato próprio, preservando a tabela e auditoria existentes.

## Harvest seletivo Sales V1 — ADAPT

Ref local consultada: `origin/codex/eva-sales-v1-final-20260826`. Esses três handlers não existem no main base auditado; não fazer merge global dessa ref.

- `supabase/functions/sales-checkout/index.ts:86–119`: lê `eva_sales_offer_allowlist` (`offer_key, product_key, display_name, price_cents, active`) e cria `eva_sales_checkout_sessions` com empresa, lead/cliente/vendedor, `idempotency_key`, hash do token, snapshot de oferta/aceite. Ainda grava `gateway_method='not_configured'` e retorna provider não configurado (`:134`). Não cria cobrança.
- `supabase/functions/asaas-webhook/index.ts:120–127`: inbox/jobs de processamento; declarado inbox-only. Reaproveitamento requer revisar migrations e contratos dependentes da ref.
- `supabase/functions/patient-provisioning/index.ts:30–82`: consulta checkout, cria `eva_authorization_requests` e `eva_patient_provisioning_jobs`; força `externalEffectsEnabled:false`, `portal_access_status='not_provisioned'`, `lsx_status='not_provisioned'`. Falta executor.

## Fluxo a implementar — PROVED_GAP

1. Resolver oferta/preço/aceite no servidor e vincular empresa, cliente financeiro, beneficiário CRM, produto, vendedor e contrato/parcela canônicos. Não há neste levantamento um comando de checkout Asaas atual que faça essa orquestração. Definir o comando com o integrador antes de criar novas RPCs.
2. Persistir intenção de emissão de cobrança ligada à parcela antes da chamada externa. Adapter recebe valor da parcela/oferta aprovada e correlação persistida. Persistir ID de cobrança em `external_charge_id` e referência de conta/empresa na correlação. Timeout de emissão deve gerar reconciliação, não nova cobrança cega. Endpoint/payload Asaas precisam de verificação documental autorizada posterior; não foram inferidos aqui.
3. Receber webhook autenticado em inbox privada por uma API restrita; reivindicar processamento com estado/lease e preservar evento para retomada. Não confirmar duplicata incompleta como concluída.
4. Aplicar recibo de provider em transação nova, ainda a especificar: validar cobrança/conta/empresa/parcela/valor, travar parcela e evento, registrar pagamento `provider='asaas'` nas tabelas canônicas, atualizar parcela, criar/ajustar recebível e auditar. Não registrar pagamento provider como `internal_eva`. Estados e cálculo de taxas precisam respeitar contratos existentes e termos reais; nenhum novo critério é aprovado por este documento.
5. Gerar trabalho de benefício/provisionamento na mesma transação que torna o pagamento elegível, com ID estável por origem. A regra que torna `CONFIRMED` ou `RECEIVED` elegível, quantidade/validade do benefício e tratamento de pagamento parcial dependem de política de produto explícita; não presumir equivalência.
6. Executor aplica benefício na autoridade `eva_clinic_entitlements` e provisiona vínculo em `eva_clinic_provider_bindings`, com idempotência e reconciliação de resultado externo desconhecido. Se necessário novo ponto de entrada de serviço, especificá-lo separadamente do RPC administrativo atual.
7. Sincronização de pagamento clínico consome outbox após recibo financeiro durável; manter estado e recibo próprios. Estorno/chargeback devem produzir compensação e avaliação de benefício/consulta conforme política aprovada, sem apagar recebimento histórico.

Sem nomes fictícios de RPC: todos os nomes acima em blocos SQL já existem. Os novos comandos das etapas 1, 4 e 6 são pendências de desenho/acordo, não APIs disponíveis.

## Candidato LSX antigo: correções obrigatórias antes de harvest

Checkout `eva-disparador-voice-mobimedical-rollout`:

- `supabase/functions/asaas-lsx-webhook/index.ts:101` acessa evento com `.from(...)` no schema padrão, mas `20260902124653_lsx_finance_intents_and_reconciliation.sql:33` cria evento em `private`. Usar API encapsulada de inbox, não expor o schema.
- Handler `:107` descarta duplicata mesmo se primeira tentativa ficou incompleta; `:121` chama clínica antes de persistir resultado financeiro, e `:123–134` não verifica erros das atualizações.
- `:120–130` sobrescreve status conforme ordem de chegada; não há política de eventos tardios. `:90` somente envia `is_paid:true`; estornos não compensam benefício/recebível.
- Intenção LSX não referencia pagamento/recebível canônicos. Usá-la somente como correlação se adaptada; não construir segundo ledger.

## Reconciliação histórica de configuração e ingresso Asaas

Atualização local desta rodada: o integrador informou inspeção somente leitura no projeto `cuzhggjtfamlhdvbzafj`, encontrando dois registros Asaas em `public.eva_finance_gateway_configs`, ambos em `homologation`, com `external_calls_enabled=false`. Este documento não reproduz valores secretos nem identifica esses registros como contas reais distintas. O fato remoto foi fornecido pelo integrador; a lane documental conferiu a origem SQL local abaixo.

Fonte auditada: `docs/eden/evidence/PR156-REMOTE-15-STATEMENTS-AUDITED-EXPORT-20260820.json`.

| Referência                            | Contrato encontrado                                                                                                                                                                           | Consequência                                                                                                                                             |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Linhas 20–26, versão `20260804131641` | `eva_finance_gateway_foundation_disabled`: cria `eva_finance_gateway_configs` com unicidade `(empresa_id,provider_key)` e `(id,empresa_id)`; cria também `eva_finance_gateway_webhook_events` | Reutilizar configuração existente; não criar outro cadastro de provider. Eventos históricos precisam permanecer distinguíveis da inbox operacional nova. |
| Linhas 29–35, versão `20260804155143` | `set_eva_finance_gateway_posture(p_empresa_id uuid,p_provider_key text,p_lifecycle_state text,p_metadata jsonb)`; metadados são postura não secreta, efeitos sempre desligados                | Não inserir token de webhook em `configuration_metadata` nem tratar postura como autenticação.                                                           |
| Linhas 56–62, versão `20260804214459` | `eva_finance_asaas_runtime_secret()` recupera chave global de API no Vault; ativação histórica foi posteriormente bloqueada                                                                   | Chave outbound não é token de webhook nem prova de vínculo conta/empresa. Não chamar o getter para descoberta de autenticação inbound.                   |
| Linhas 65–71, versão `20260804214525` | Ledger Asaas histórico com `external_reference`/`asaas_payment_id` por empresa                                                                                                                | Reconciliar a existência e uso histórico antes de conectar recibos; não declarar a inbox nova segundo ledger.                                            |

O export é evidência histórica, não uma migration para replay. `supabase/migrations/20260809193000_eva_finance_v11_unified_core.sql:891` mantém a autorização Asaas falsa; `:921–948` bloqueia ativação preservando o tipo remoto. Esses gates não foram alterados.

### Implementação local já preparada

- `supabase/functions/_shared/asaas-payment-event.ts`: normalização de payload em DTO mínimo, sem dados de paciente/cliente; categorias de evento não concedem benefício.
- `supabase/functions/_shared/asaas-event-inbox.ts`: recebe contexto confiável de empresa/conta e chama `eva_finance_asaas_event_receive`.
- `supabase/migrations/20260905005132_eva_finance_asaas_event_inbox.sql`: inbox privada normalizada, idempotente por conta/evento, permanece `PENDING_PROCESSING`; não grava pagamento, recebível ou benefício. É candidata local, não prova de aplicação remota.
- `supabase/functions/_shared/asaas-webhook-handler.ts`: handler injetável com autenticação anterior à leitura/persistência, limite de corpo e respostas seguras; retorna 202 pendente. Não há endpoint produtivo nem autenticação concreta cadastrada por esta entrega.

### Bloqueio de configuração/dados e implementação restante

O vínculo **credencial de webhook validada → configuração financeira existente → conta Asaas → empresa** não foi encontrado nos contratos inspecionados. Dois registros de configuração não equivalem a duas contas: podem representar posturas de empresas para uma conta compartilhada ou contas distintas, o que precisa de evidência. Não escolher `accountRef` arbitrariamente a partir do corpo, nem usar o ID público da configuração como prova de autenticação.

Implementação restante e possível após reconciliar esse dado: adaptador de autenticação que valida o token inbound no servidor, resolve o vínculo à configuração existente, lê apenas `id,empresa_id,provider_key,lifecycle_state,external_calls_enabled` e entrega `{empresaId,accountRef}` ao handler pronto. Ausência/ambiguidade de vínculo deve produzir indisponibilidade, sem persistência atribuída a um tenant por suposição. Testes devem cobrir configuração ausente, provider divergente, credencial vinculada a outro config e conta ambígua.

Essa falta de configuração não impede testar parser, inbox e handler com contexto sintético explicitamente confiável. Impede declarar recepção autenticada real implementada. Nenhuma nova autoridade de configuração, nome de chave, token ou política foi criada para encobrir a lacuna. Posting financeiro e concessão de benefício continuam sendo implementação própria pendente, separada da autenticação inbound.

### Cobertura necessária além do ingresso

Reaproveitar DB10/DB13/DB14 financeiros, `eva_finance_receipt_confirmation_gate.test.sql`, `eva_client_clinic_operating_model.test.sql` e `eva_clinic_authorization_negatives.test.sql`. Acrescentar fixture isolada com cobrança fake -> inbox -> pagamento/recebível -> benefício -> provisioning fake, duplicata concorrente, queda após inserção, evento fora de ordem, divergência de valor/empresa, estorno e timeout ambíguo. Testes de texto não substituem essa prova. Nenhum desses testes foi executado para produzir este documento.
