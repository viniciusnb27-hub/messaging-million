# 5. Modelo de dados

[← Índice](README.md) · Anterior: [Fluxos](04-fluxos.md) · Próximo: [Integrações](06-integracoes.md)

> **Resumo.** Os dados ficam num banco Postgres 17 em São Paulo. Há duas áreas: `public`, que a aplicação lê com
> regras por linha (RLS), e `private`, onde ficam os dados do paciente e que **nenhum navegador consegue acessar**.
> CPF, telefone de verificação, IP, códigos e PIN são guardados como resumo criptográfico (hash) sempre que o valor
> original não é necessário. O prontuário médico não fica aqui: fica na plataforma clínica (LSX).

Fonte: catálogo do banco de produção lido em 23/10/2026 (somente leitura) e `supabase/migrations/`. A lista de colunas é
a do banco; tipos `uuid`, `text`, `timestamptz`, `bigint` (valores em centavos), `jsonb`.

## 5.1 Diagrama entidade-relacionamento (essencial)

```mermaid
erDiagram
  AUTH_USERS ||--|| EVA_PATIENT_AUTH_ACCOUNTS : "conta do paciente"
  AUTH_USERS ||--o{ EVA_PATIENT_AUTH_DEVICES : "sessões por aparelho"
  AUTH_USERS ||--o{ EVA_PATIENT_TERMS_ACCEPTANCES : "aceita"
  AUTH_USERS ||--o{ EVA_PATIENT_PRIVACY_ACCEPTANCES : "aceita"
  EVA_PATIENT_PRINCIPAL_BINDINGS }o--|| AUTH_USERS : "vincula"
  EVA_PATIENT_PRINCIPAL_BINDINGS }o--|| EVA_FINANCE_CUSTOMERS : "cliente"
  EVA_FINANCE_OFFERS ||--o{ EVA_FINANCE_CONTRACTS : "origina"
  EVA_PATIENT_PLAN_OFFER_TERMS ||--|| EVA_FINANCE_OFFERS : "aprovação p/ portal"
  EVA_FINANCE_CUSTOMERS ||--o{ EVA_FINANCE_CONTRACTS : "contrata"
  EVA_FINANCE_CONTRACTS ||--o{ EVA_FINANCE_INSTALLMENTS : "parcelas"
  EVA_FINANCE_INSTALLMENTS ||--o{ EVA_FINANCE_PAYMENTS : "pagamentos"
  EVA_FINANCE_CONTRACTS ||--o| EVA_PATIENT_PLAN_SUBSCRIPTIONS : "assinatura Asaas"
  EVA_PATIENT_PLAN_SUBSCRIPTIONS ||--o{ EVA_PATIENT_PLAN_SUBSCRIPTION_PERIODS : "períodos"
  EVA_FINANCE_CONTRACTS ||--o{ EVA_PATIENT_PLAN_SLOTS : "vagas de dependentes"
  EVA_FINANCE_CONTRACTS ||--o| EVA_FINANCE_CONTRACT_CANCELLATIONS : "cancelamento"
  EVA_FINANCE_ASAAS_EVENT_INBOX ||--o{ EVA_FINANCE_PAYMENTS : "concilia"
  EVA_FINANCE_CUSTOMERS ||--o{ EVA_CLINIC_ENTITLEMENTS : "direito de uso"
  EVA_FINANCE_CUSTOMERS ||--o{ EVA_CLINIC_PROVIDER_BINDINGS : "vínculo LSX"
  EVA_CLINIC_PROVIDER_BINDINGS ||--o{ EVA_CLINIC_FINANCIAL_RECONCILIATIONS : "sincronização"
  EVA_FINANCE_CUSTOMERS ||--o{ EVA_CLINIC_EMERGENCY_SESSIONS : "sessões de PA"
```

Nomes do diagrama em maiúsculas por convenção do Mermaid; no banco são minúsculos. Todas as tabelas têm `empresa_id`
(isolamento por empresa) e, nas de produto, `product_id`.

## 5.2 Convenções

| Convenção                                | Significado                                                        |
| ---------------------------------------- | ------------------------------------------------------------------ |
| `*_hash`, `*_sha256`                     | Resumo SHA-256/HMAC; o valor original não é guardado               |
| `*_cents`                                | Valor em centavos de real (inteiro, sem arredondamento)            |
| `command_id`                             | Referência a `public.eva_commands` (comando auditado, idempotente) |
| `lease_*`, `attempts`, `next_attempt_at` | Controle de concorrência e repetição de workers                    |
| `status`                                 | Domínio fechado por `CHECK` no banco                               |
| `safe_error`                             | Código de erro sem dado pessoal                                    |

## 5.3 Identidade e autenticação do paciente (schema `private`)

| Tabela                                     | Finalidade                                         | Colunas principais                                                                                                                                                                       |
| ------------------------------------------ | -------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `eva_patient_auth_accounts`                | Conta do paciente e PIN                            | `user_id`, `empresa_id`, `pin_hash`, `pin_set_at`, `pin_version`, `failed_pin_attempts`, `native_credential_version`                                                                     |
| `eva_patient_auth_devices`                 | Sessão por aparelho (token do Auth cifrado)        | `token_hash`, `user_id`, `ciphertext` (AES-256-GCM), `unlocked_until`, `expires_at`, `revoked_at`, `otp_verified_at`                                                                     |
| `eva_patient_auth_challenges`              | Desafio OTP de login                               | `token_hash`, `identifier_hash`, `browser_hash`, `ip_hash`, `status`, `attempts`, `expires_at`                                                                                           |
| `eva_patient_auth_pin_attempts`            | Registro de tentativas de PIN (base dos bloqueios) | `identifier_hash`, `ip_hash`, `browser_hash`, `outcome`, `created_at`                                                                                                                    |
| `eva_patient_auth_pin_logins`              | Reserva de login por PIN                           | `identifier_hash`, `ip_hash`, `status`, `new_device`, `expires_at`                                                                                                                       |
| `eva_patient_auth_notices`                 | Avisos de segurança no WhatsApp                    | `user_id`, `kind`, `status`, `outbox_id`                                                                                                                                                 |
| `eva_patient_self_registration_challenges` | Cadastro com OTP                                   | `challenge_sha256`, `full_name`, `phone`, `cpf_key_hash`, `phone_key_hash`, `request_ip_hash`, `otp_sha256`, `verification_attempts`, `delivery_generation`, `expires_at`, `scrubbed_at` |
| `eva_patient_self_registration_consents`   | Consentimento do cadastro                          | `challenge_id`, `user_id`, `consent_version`, `accepted_at`, `request_ip_hash`                                                                                                           |
| `eva_patient_registration_native`          | Estado do cadastro no BFF                          | `token_hash`, `browser_hash`, `status`, `send_attempts`, `expires_at`                                                                                                                    |
| `eva_patient_password_recovery_challenges` | Recuperação (fluxo legado)                         | `otp_sha256`, `verification_attempts`, `expires_at`, `request_ip_hash`                                                                                                                   |
| `eva_patient_principal_bindings`           | Liga a conta do portal ao cliente e produto        | `patient_auth_user_id`, `client_id`, `product_id`, `status`, `phone_verified_at`, `revoked_at`                                                                                           |
| `eva_patient_principal_reservations`       | Reserva de vínculo durante o cadastro              | `token_hash`, `phone_hash`, `status`, `expires_at`                                                                                                                                       |

`scrubbed_at` indica que nome e telefone em texto do desafio de cadastro foram apagados depois do uso.

## 5.4 Termos, privacidade e consentimento (schema `private`, _append-only_)

| Tabela                                | Finalidade                                           | Colunas principais                                                                           |
| ------------------------------------- | ---------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `eva_patient_terms_versions`          | Versões dos Termos de Uso                            | `version_id`, `effective_at`, `content_sha256`                                               |
| `eva_patient_privacy_policy_versions` | Versões da Política de Privacidade                   | `version_id`, `effective_at`, `content_sha256`                                               |
| `eva_patient_terms_acceptances`       | Aceite dos Termos                                    | `user_id`, `version_id`, `content_sha256`, `accepted_at`, `user_agent`, `ip_hash`, `channel` |
| `eva_patient_privacy_acceptances`     | Aceite da Política                                   | idem                                                                                         |
| `privacy_audit_events`                | Trilha de auditoria de privacidade                   | `subject_type`, `event_type`, `actor_role`, `payload`, `created_at`                          |
| `privacy_legal_holds`                 | Bloqueio legal que impede eliminação                 | `user_id`, `scope`, `reason`, `placed_at`, `released_at`                                     |
| `retention_candidates`                | Registros elegíveis à retenção (nunca apaga sozinho) | `policy_key`, `source_table`, `eligible_at`, `status`, `active_legal_hold`                   |
| `public.privacy_requests`             | Pedido do titular (exportação/eliminação)            | `request_type`, `status`, `scope`, `idempotency_key`, `processed_at`                         |

## 5.5 Planos, contratos e cobrança

| Tabela                                   | Schema  | Finalidade                               | Colunas principais                                                                                                                                               |
| ---------------------------------------- | ------- | ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `eva_finance_offers`                     | public  | Oferta (plano) com aprovação             | `product_key`, `name`, `billing_interval`, `amount_cents`, `active`, `sale_approval`                                                                             |
| `eva_patient_plan_offer_terms`           | private | Oferta aprovada e vinculada ao portal    | `offer_id`, `plan_code`, `amount_cents`, `total_lives`, `approval_version`, `provider_plan_id` (plano na LSX)                                                    |
| `eva_finance_customers`                  | public  | Cliente (PF/PJ)                          | `person_kind`, `legal_name`, `document`, `email`, `phone`, `status`                                                                                              |
| `eva_finance_contracts`                  | public  | Contrato                                 | `customer_id`, `offer_id`, `status`, `starts_at`, `monthly_amount_cents`, `lives_count`, `fidelity_*`, `terms_version_id`, `commercial_snapshot`, `cancelled_at` |
| `eva_finance_installments`               | public  | Parcelas                                 | `contract_id`, `installment_number`, `due_date`, `amount_cents`, `status`, `external_charge_id`                                                                  |
| `eva_finance_payments`                   | public  | Pagamentos conciliados                   | `installment_id`, `provider`, `provider_payment_id`, `status`, `amount_cents`, `paid_at`, `reversed_at`                                                          |
| `eva_finance_receivables`                | public  | Recebíveis (líquido, taxa do provedor)   | `payment_id`, `gross/net/tax_amount_cents`, `provider_fee_amount_cents`, `status`                                                                                |
| `eva_patient_plan_subscriptions`         | private | Assinatura no Asaas                      | `contract_id`, `intent_id`, `external_reference`, `amount_cents`, `first_due_date`, `provider_subscription_id`, `provider_customer_id`, `status`, `version`      |
| `eva_patient_plan_subscription_periods`  | private | Cada mês da assinatura                   | `subscription_id`, `period_no`, `due_date`, `coverage_until`, `provider_payment_id`, `status`                                                                    |
| `eva_patient_plan_slots`                 | private | Vagas de dependentes                     | `contract_id`, `slot_no`, `cpf_sha256`, `claimed_user_id`, `beneficiary_client_id`                                                                               |
| `eva_patient_plan_dependent_removals`    | private | Remoções de dependente                   | `slot_no`, `cpf_sha256`, `removed_by`, `removed_at`                                                                                                              |
| `eva_patient_plan_change_requests`       | private | Pedido de troca de plano                 | `from_plan_code`, `to_plan_code`, `effective_on`, `status`                                                                                                       |
| `eva_finance_contract_cancellations`     | private | Cancelamento com cotação                 | `cancelled_at`, `access_until`, `months_used`, `remaining_months`, `fine_cents`, `fine_reason`, `quote_sha256`, `terms_version_id`, `ip_hash`                    |
| `eva_finance_contract_provider_cancels`  | private | Cancelamento da assinatura no Asaas      | `provider_subscription_id`, `status`, `attempts`, `last_error_code`                                                                                              |
| `eva_finance_contract_provider_charges`  | private | Cobranças avulsas (ex.: multa)           | `kind`, `amount_cents`, `due_date`, `status`, `provider_payment_id`, `payment_url`                                                                               |
| `eva_finance_asaas_event_inbox`          | private | Caixa de entrada de webhooks             | `account_ref`, `event_id` (único por conta), `normalized_event`, `status`, `processing_attempts`, `hold_reason`                                                  |
| `eva_finance_asaas_payment_correlations` | private | Correlação pagamento × parcela × direito | `provider_payment_id`, `external_reference`, `installment_id`, `expected_amount_cents`, `entitlement_type`, `valid_until`                                        |

## 5.6 Clínica (LSX)

| Tabela                                                    | Schema  | Finalidade                                              | Colunas principais                                                                                     |
| --------------------------------------------------------- | ------- | ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| `eva_clinic_product_config`                               | public  | Configuração do provedor clínico                        | `provider_key`, `base_url` (só domínio aprovado), `enabled`, `effect_mode`                             |
| `eva_clinic_provider_bindings`                            | public  | Vínculo cliente × paciente na LSX                       | `client_id`, `provider_client_ref_hash`, `provider_client_ref_hint`, `status`, `last_verified_at`      |
| `eva_clinic_entitlements`                                 | public  | Direito de uso (PA)                                     | `client_id`, `entitlement_type`, `status`, `remaining_uses`, `valid_from`, `valid_until`               |
| `eva_clinic_financial_reconciliations`                    | private | Sincronização do estado financeiro na LSX               | `binding_id`, `cpf_sha256`, `financial_state`, `status`, `attempts`, `next_attempt_at`, `receipt_hash` |
| `eva_clinic_financial_syncs`                              | private | Primeira sincronização após pagamento                   | `cpf_sha256`, `financial_state`, `status`, `provider_patient_id`, `receipt_hash`                       |
| `eva_clinic_emergency_sessions`                           | private | Sessões de pronto atendimento                           | `beneficiary_client_id`, `idempotency_key`, `status`, `consultation_code`, `magic_link`, `finished_at` |
| `eva_clinic_trial_provisionings`                          | private | Degustação na LSX                                       | `client_id`, `provider_plan_id`, `cpf_sha256`, `status`                                                |
| `eva_clinic_consultation_terminal_receipts`               | private | Comprovante de fim de consulta                          | `consultation_code`, `status`, `ended_at`, `receipt_hash`, `doctor_cpf_hash`, `doctor_crm_hash`        |
| `eva_clinic_provider_completion_webhook_events`           | private | Webhooks "consulta concluída"                           | `provider_event_id`, `request_sha256`, `completed_at`, `outcome`                                       |
| `eva_clinic_whatsapp_video_sessions` / `_identity_checks` | private | Link de vídeo pelo WhatsApp e verificação de identidade | `conversation_id`, `status`, `failed_attempts`, `expires_at`                                           |

O `magic_link` é de uso único e emitido pela LSX; nenhum dado clínico (queixa, diagnóstico, prescrição) é armazenado.

## 5.7 Auditoria e controle

| Tabela                                                        | Finalidade                                                                                                                              |
| ------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `public.eva_commands`                                         | Todo comando sensível: tipo, chave de idempotência, capacidade exigida, classe de risco, se tem efeito externo, quem aprovou, resultado |
| `public.eva_event_ledger`                                     | Livro de eventos de domínio (append-only): agregado, tipo, motivo, correlação e causa                                                   |
| `private.eva_feature_flag_defaults` / `_overrides` / `_audit` | Flags por empresa e trilha de alteração (valor anterior, novo, motivo, quem)                                                            |

## 5.8 Proteções do banco sobre esses dados

- RLS ligada em **100% das tabelas de `public`** (0 sem RLS em 23/10/2026). Todas as tabelas `private` da MobiMedical
  listadas acima têm RLS ligada e, em geral, **nenhuma policy** (nega tudo para `anon` e `authenticated`); o acesso é só
  por funções do servidor. Em todo o schema `private` ainda há 81 tabelas sem RLS (de outros módulos), protegidas
  pela ausência de GRANT; ligar RLS nelas é item da auditoria de 23/10/2026.
- Funções `SECURITY DEFINER` com `search_path` fixo; `REVOKE ALL ... FROM public, anon, authenticated` nas funções do paciente.
- Extensões: `pgcrypto` (bcrypt/HMAC), `supabase_vault` (segredos), `pgmq`, `pg_stat_statements`.
- Dicionário completo e sempre atual: gerar com `supabase gen types` ou consultar `information_schema` no ambiente de homologação.
