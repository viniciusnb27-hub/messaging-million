# Asaas go-live: LSX suspension choice (2026-10-16)

`activate-patient-finance.yml` used to block forever with
`lsx_inactivation_permission_unverified`: LSX has no read-only way to prove the
clinic setting "Permitir que a clínica inative pacientes", and calling
`toggle-patient-status` to test it would change a real patient.

EVA does all billing and inactivation (the LSX white-label is not used). The
owner now chooses one of two explicit paths in the workflow. Both are recorded
verbatim (`clinicSuspension`: mode, text, owner reference UUID, date, hash) in
every activation receipt and in the activation journal.

| `lsx_suspension_mode`                    | `lsx_owner_attestation` (exact text)                                    | Worker setting `EVA_CLINIC_SUSPENSION_MODE` |
| ---------------------------------------- | ----------------------------------------------------------------------- | ------------------------------------------- |
| `owner_attested_lsx_permission`          | `CONFIRMO QUE A LSX HABILITOU A INATIVACAO DE PACIENTES DA MOBIMEDICAL` | `provider_toggle`                           |
| `manual_review_without_lsx_inactivation` | `ACEITO SUSPENSAO MANUAL SEM INATIVACAO NA LSX`                         | `manual_review`                             |

- `lsx_attestation_date` is `YYYY-MM-DD` (São Paulo calendar), not in the
  future and at most 30 days old.
- The owner reference is the existing `owner_reference_id` input; the runner
  already proves it is the active C-Level owner with `finance.management.manage`.
- `not_selected` (default) keeps the old blocker. Wrong text, a swapped text,
  a bad date or no owner reference gives `lsx_owner_attestation_invalid`.
  Credential and origin blockers still apply on both paths.

## What the inbox worker does with each mode

Access in the EVA portal always follows the EVA entitlement: a patient who stops
paying loses EVA access whichever mode is set. The mode only controls the LSX
patient status (LSX app access and per-life cost).

- `provider_toggle`: as before, EVA removes the plan, sets the financial tag and
  calls `toggle-patient-status`. If LSX answers **403**, the reconciliation stays
  `UNKNOWN` (no receipt) **and** an OPEN row is written to
  `public.eva_data_quality_issues` (`issue_code` `lsx_suspension_forbidden`, or
  `lsx_reactivation_forbidden` for a paying patient; severity `BLOCKING`).
- `manual_review`: EVA removes the plan and sets the tag but never deactivates
  in LSX. It writes an OPEN `lsx_suspension_manual_review` row (severity
  `ERROR`) and keeps the reconciliation `UNKNOWN`. Reactivating a paying
  patient still uses the toggle.

Rows hold identifiers only (reconciliation id, EVA client id, LSX patient id,
financial status/version, action text); no CPF, name, e-mail or phone. C-Level
reads them through the existing `executive.read` RLS policy.

After a person inactivates the patient in the LSX panel, the next read-only
reconcile matches, the reconciliation becomes `VERIFIED` (binding `REVOKED`) and
the row is set to `RESOLVED`. If the review row cannot be written, the worker
run fails (HTTP 503) after committing the `UNKNOWN` completions, so the
scheduler logs show it; nothing is dropped silently.

Read-only check:

```sql
select issue_code, severity, status, entity_id, evidence->>'providerPatientId' lsx_patient,
       evidence->>'financialStatus' financial_status, detected_at
  from public.eva_data_quality_issues
 where entity_type = 'clinic.financial_reconciliation'
 order by detected_at desc;
```

## Release

`deploy-production.yml` manifest `eva_asaas_golive_20261016`: deploys only
`asaas-payment-inbox-worker` plus the matching application (the activation needs
both at the same SHA). No migration. Run it with `deploy_edge_functions=true`,
`deploy_application=true` and every other flag `false`.

## Roteiro de configuração para o dono (atualizado em 22/10/2026)

A sincronização Eva → LSX (ativar, mudar validade e suspender a vida na LSX)
roda dentro do worker que dá baixa nos pagamentos do Asaas
(`asaas-payment-inbox-worker`). Desde 22/10 um valor errado nessas variáveis
**não para mais a baixa**: só a sincronização com a LSX fica desligada naquela
rodada, e o motivo aparece no recibo da rodada em
`clinicFinancialSync.configError` (e no log da função como
`clinic financial sync off: <código>`).

### Caminho recomendado

Use o workflow de ativação (`activate-patient-finance.yml`). Ele grava as cinco
variáveis juntas, com os valores certos, e registra sua escolha de suspensão
(tabela acima). Não edite uma variável sozinha no painel da Supabase.

### O que cada variável precisa ter

| Variável                                  | Valor certo                                                                                                              |
| ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `EVA_CLINIC_FINANCIAL_SYNC_ENABLED`       | `true` (qualquer outro valor = sincronização desligada, sem erro)                                                        |
| `EVA_CLINIC_REAL_EFFECTS`                 | `1`                                                                                                                      |
| `EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION` | `{"enabled":true,"empresaId":"8669ed16-61bf-41e1-a95a-35d27ea2972e","productId":"60b8234a-cc43-4976-81ed-2919b3fde541"}` |
| `EVA_CLINIC_SUSPENSION_MODE`              | `provider_toggle` (a Eva inativa na LSX) ou `manual_review` (alguém inativa no painel LSX); vazio = `provider_toggle`    |

### Códigos de erro e o que fazer

| `configError`                                 | Causa                                                               | Correção                             |
| --------------------------------------------- | ------------------------------------------------------------------- | ------------------------------------ |
| `clinic_financial_sync_gate_off`              | sincronização ligada, mas `EVA_CLINIC_REAL_EFFECTS` não é `1`       | pôr `1` ou desligar a sincronização  |
| `clinic_financial_sync_authorization_invalid` | JSON quebrado, `enabled` não é `true`, empresa ou produto diferente | colar o JSON da tabela acima         |
| `clinic_suspension_mode_invalid`              | modo diferente dos dois aceitos                                     | `provider_toggle` ou `manual_review` |

### Conferir depois de mudar

1. Na tela "Clínica EVA", bloco "Prontidão clínica verificada no servidor", a
   linha "Sincronização com a LSX" fica "Verificado". Por trás, a função `eva-clinic-readiness` devolve
   `financialSync`: `{"enabled":true,"suspension":"...","error":null}`, ou o código
   do erro; nunca valores secretos.
2. Na próxima rodada do worker (1 por minuto), o recibo mostra
   `clinicFinancialSync` sem `configError`.

### Quando o acesso termina

Pré-pago, com **carência de 10 dias** (padrão desde o trem 19, confirmado pelo dono em
26/10): vencida a fatura, o cliente fica INADIMPLENTE e segue ativo na LSX por 10
dias; no 11º dia vira SUSPENSO e a LSX inativa. O texto abaixo é o registro de 16/10,
antes da carência: o acesso (pronto atendimento, consultas e a vida na LSX)
termina às 23:59 de São Paulo do último dia pago (véspera do próximo
vencimento). A Eva manda para a LSX `plan_expiry_date` = esse último dia. Com a
sincronização ligada, a vida é suspensa na primeira rodada do worker depois da
meia-noite. Renovação paga antes disso estende a validade na hora, sem
interrupção.
