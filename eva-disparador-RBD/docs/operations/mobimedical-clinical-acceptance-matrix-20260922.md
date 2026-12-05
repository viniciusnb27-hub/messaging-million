# MobiMedical: matriz de aceite clínico e prova de conclusão

Estado desta matriz: **CANDIDATO / NÃO AUTORIZADO PARA CANÁRIO**.

Base analisada: `6f0469f641ff9296781b273ec7eece94f65c47fd` (worktree isolado),
em conjunto com `docs/operations/mobimedical-patient-scope-investigation-20260922.md`
e `docs/operations/mobimedical-commercial-closure-readiness-20260922.md`.
Não houve consulta remota, chamada de fornecedor, envio, cobrança, criação de
paciente ou uso de dado clínico real para produzir este documento.

## Decisão de aceite

O aceite clínico deve permanecer **bloqueado** até que existam, no mesmo SHA
publicado e em ambiente controlado, as duas provas independentes abaixo:

1. **Agendamento:** callback assinado do MobiMedical, com correlação exata ao
   handoff e ao pedido de consulta, persiste um recibo de conclusão e marca o
   `appointments.status` como `completed` numa transação idempotente.
2. **PA/urgência:** um boundary autorizado — por exemplo, callback de
   fornecedor assinado e processado por serviço interno, ou outro executor
   interno tenant-bound — correlaciona a conclusão ao
   `eva_clinic_emergency_sessions.id` e chama
   `eva_clinic_emergency_session_reconcile_finished` com recibo verificável.

Hoje a primeira trilha está modelada para a jornada agendada. A segunda tem
storage e RPC terminal, mas não tem boundary de conclusão implementado nem
contrato de conclusão do fornecedor. `ACTIVE`, `UNKNOWN`, consulta aberta,
retorno do navegador, `consultation_code` ou magic link não são prova de
término.

## Modelo observado no código

| Jornada         | Caminho atual                                                                                                                                   | Terminalidade observável                                                                            | Lacuna de aceite                                                                                                                                               |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| PA/urgência     | `eva-clinic-emergency-session` → `eva_clinic_emergency_session_claim` → `createEmergencyConsultation` → `eva_clinic_emergency_session_complete` | `COMMIT_PENDING → ACTIVE` ou `UNKNOWN`; `FINISHED` só pelo RPC terminal                             | `eva_clinic_emergency_session_reconcile_finished` é `service_role`-only e não há caller; falta contrato do fornecedor para correlacionar tentativa e conclusão |
| Agendamento     | `eva-clinic-appointment` → `eva_clinic_provider_claim` → `createConsultation` → `appointments(status=confirmed)`                                | callback HMAC → `eva_clinic_provider_completion_record` → `appointments(status=completed)` + recibo | exige configuração real do callback, segredo no cofre e prova de que o fornecedor entrega os campos/semântica exatos                                           |
| Primeiro acesso | handoff → OTP verificado → conta/escopo clínico                                                                                                 | pode ocorrer **antes da consulta**, conforme a jornada aprovada; não equivale a conclusão clínica   | não usar criação de conta, OTP verificado, retorno ou login como substituto do recibo de conclusão                                                             |

Referências de implementação: `supabase/migrations/20260905194753_eva_clinic_emergency_sessions.sql`,
`supabase/migrations/20260906161627_eva_closure_clinical_convergence.sql`,
`supabase/functions/eva-clinic-emergency-session/index.ts`,
`supabase/functions/eva-clinic-appointment/index.ts` e
`supabase/functions/_shared/mobmedical.ts`.

## Critérios de aceite

Cada critério precisa de um recibo identificável, sem CPF, token, URL privada,
nome ou dado clínico no chat, log ou artefato público.

| ID     | Critério                                                                        | Evidência mínima                                                                                                                                                                                                                     | Resultado sem a evidência                                                                                     |
| ------ | ------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------- |
| CLN-01 | O contexto autenticado seleciona exatamente uma empresa, produto e beneficiário | request/response redigido de `eva_clinic_authorized_request` ou `eva_clinic_emergency_session_authorize`, com IDs truncados/hasheados                                                                                                | BLOQUEAR; não aceitar seleção administrativa persistida, querystring ou magic link                            |
| CLN-02 | PA só cria uma tentativa autorizada e idempotente                               | recibo de `claim` com `attemptId` redigido, `idempotency_key` não reutilizado em outro escopo e ledger correspondente                                                                                                                | BLOQUEAR nova tentativa; `IN_PROGRESS`/`UNKNOWN` não pode liberar retry cego                                  |
| CLN-03 | A sessão PA retornada é do origin aprovado e não é prova terminal               | resposta sintética `ACTIVE` com origin aprovado, sem seguir o link                                                                                                                                                                   | PASSA somente para acesso à sessão; não passa conclusão                                                       |
| CLN-04 | PA concluída tem recibo verificável e vínculo permanente                        | provider receipt bruto preservado fora do repositório, `receipt_sha256`, `provider_receipt_ref`, `provider_finished_at`, `consultation_code`, tentativa e tenant correlacionados                                                     | BLOQUEAR; `ACTIVE`, expiração, erro de rede ou retorno do browser ficam não terminais                         |
| CLN-05 | RPC PA terminal é atômico e idempotente                                         | primeira chamada retorna `FINISHED,idempotent=false`; replay byte-a-byte retorna `FINISHED,idempotent=true`; divergência retorna conflito sem segunda gravação                                                                       | BLOQUEAR publicação; não chamar RPC manualmente em produção                                                   |
| CLN-06 | Existe boundary autorizado para PA terminal                                     | teste negativo sem assinatura/credencial interna, tenant divergente, attempt divergente ou payload adulterado; teste positivo com callback/execução interna autenticada, tenant-bound e escopo exato; recibo mostra a chamada ao RPC | BLOQUEAR; `service_role` isolado sem caller/boundary tenant-bound não é prova de produto                      |
| CLN-07 | Agendamento revalida slot antes do commit e não faz retry cego                  | recibos de catálogo/slot, claim e resposta `CONFIRMED`, `REJECTED` ou `UNKNOWN`                                                                                                                                                      | BLOQUEAR qualquer retry após `UNKNOWN`                                                                        |
| CLN-08 | Callback agendado aceita somente HMAC do raw body atual                         | timestamp dentro da janela, assinatura `v1`, hash do raw body e resposta `{ok}` sem dados                                                                                                                                            | rejeitar antes do banco; não persistir evento/recibo                                                          |
| CLN-09 | Callback correlaciona handoff, request e referência exata                       | `provider_reference` do callback igual ao request; mismatch retorna `NOT_COMPLETED` sem receipt e sem replay lock                                                                                                                    | BLOQUEAR; não aceitar apenas `event_id` ou `consultation_code`                                                |
| CLN-10 | Conclusão agendada marca appointment e grava um único recibo                    | transação mostra `confirmed → completed`, `eva_clinic_provider_completion_receipts`, command/event ledger e replay exato                                                                                                             | BLOQUEAR somente o acesso/benefício que dependa da conclusão; não bloquear o primeiro acesso OTP pré-consulta |
| CLN-11 | Falhas e divergências são fail-closed                                           | evidências sintéticas para HMAC inválido, timestamp vencido, evento extra, referência errada, replay divergente, request/tenant/handoff incompatíveis                                                                                | nenhum OTP, conta, envio, cobrança ou mudança de credencial                                                   |
| CLN-12 | SHA, migrations, Functions e runtime são o mesmo candidato                      | `git rev-parse HEAD`, manifesto de Functions, `/readyz`/`/releasez` e receipt de CI do mesmo SHA                                                                                                                                     | não declarar pronto por PR, build, `accepted` ou health isolado                                               |

## Paths, testes e recibos esperados

| Área                           | Paths/artefatos                                                                                                                                                                                        | Testes a executar no candidato                                                                                                                                          | Recibo que deve ser guardado                                                     |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| Escopo e autorização           | `supabase/functions/eva-clinic-emergency-session/index.ts`; `supabase/functions/eva-clinic-appointment/index.ts`; RPCs de autorização                                                                  | `tests/unit/clinic-emergency-session-edge.test.ts`; testes de escopo/portal já existentes                                                                               | status HTTP, RPC esperado, escopo redigido e ausência de CPF/segredo na resposta |
| PA lifecycle                   | `20260905194753_eva_clinic_emergency_sessions.sql`; `20260906161627_eva_closure_clinical_convergence.sql`                                                                                              | pgTAP de claim/complete/reconcile, incluindo concorrência e replay; hoje não há prova de caller terminal autenticado                                                    | resultado do RPC, transição de status, ledger e contagem de uma tentativa/recibo |
| PA provider boundary           | `supabase/functions/_shared/mobmedical.ts`; `eva-clinic-emergency-session`                                                                                                                             | `tests/unit/clinic-emergency-session-edge.test.ts`                                                                                                                      | `ACTIVE` ou `UNKNOWN` redigido; nunca usar isso como `FINISHED`                  |
| Agendamento                    | `supabase/functions/eva-clinic-appointment/index.ts`; migrations de appointment/claim                                                                                                                  | suíte de appointment/claim + pgTAP de `UNKNOWN`, conflito e no-blind-retry                                                                                              | provider reference redigida, request/appointment IDs redigidos e outcome         |
| Callback de conclusão          | `supabase/functions/eva-clinic-provider-completion-webhook/index.ts`; `20260919140508_eva_clinic_provider_completion_webhook.sql`; `20260919141352_eva_clinic_provider_completion_reference_guard.sql` | `tests/unit/clinic-provider-completion-webhook-contract.test.ts`; `tests/unit/clinic-provider-completion-webhook-edge.test.ts`                                          | timestamp, SHA do raw body, resultado RPC, `replayed`, sem payload clínico       |
| Persistência terminal agendada | `20260922122133_mobimedical_checkout_tenant_authorization_and_clinic_completion.sql`; `20260919133822_eva_patient_completed_consultation_first_access.sql`                                             | `tests/unit/mobimedical-checkout-clinic-completion-forward-fix.test.ts`; `tests/unit/patient-completed-consultation-access-contract.test.ts`; pgTAP de transação/replay | status anterior/novo, receipt ID redigido, command/event IDs redigidos           |
| Inventário/publicação          | `supabase/config.toml`; `supabase/functions/inventory.extensions.json`; `docs/releases/eva-clinic-provider-completion-webhook-manifest-20260919.json`                                                  | inventário/manifesto e CI do SHA final                                                                                                                                  | SHA exato, workflow/run, migration/function inventory e `/readyz`/`/releasez`    |

Os testes unitários acima verificam contratos e boundaries locais; não provam
que o fornecedor esteja configurado, que um callback real esteja chegando ou
que uma consulta tenha sido concluída. O teste SQL local/pgTAP deve ser
executado em ambiente isolado, sem Docker compartilhado e sem Supabase remoto.

## Dados exatos ainda ausentes do fornecedor

Solicitar ao fornecedor, em ambiente de homologação e sem paciente real, uma
especificação versionada ou exemplo sintético que responda **todos** os itens
abaixo. Não preencher lacunas por inferência do adapter atual.

### Jornada agendada

- nome e versão do evento de conclusão e se há um único evento por consulta;
- endpoint/callback de destino, método, `Content-Type`, política de timeout,
  retry, ordenação e reentrega;
- `event_id` estável, `appointment/request reference` e a referência que deve
  ser exatamente igual ao `provider_reference` persistido em EVA;
- timestamp de término, timezone/precisão e semântica de `COMPLETED` versus
  cancelada, no-show, não iniciada ou inconclusiva;
- assinatura: algoritmo, string assinada, encoding, rotação e janela de
  relógio; o contrato EVA atualmente espera HMAC-SHA-256 de
  `timestamp.rawBody` em `x-eva-clinic-signature: v1=<hex>`;
- confirmação de que o callback não exige CPF, nome, token de sessão ou
  conteúdo clínico no payload.

### PA/urgência

- se o fornecedor emite evento de conclusão para a consulta de PA, e não só
  para agendamento;
- identificador estável que liga o evento à tentativa EVA (`attemptId`) ou ao
  `consultation_code`, e regra de correlação tenant/produto;
- `provider_receipt_ref` imutável, conteúdo canônico cujo SHA-256 será salvo e
  `provider_finished_at` verificável;
- distinção entre consulta aberta/ativa, expirada, abandonada, cancelada,
  falha de provider e conclusão efetiva;
- garantia de reentrega idempotente e comportamento para referência divergente;
- confirmação de que o evento é emitido após o atendimento efetivamente
  terminar, não ao criar a sessão ou ao abrir o magic link.

No adapter versionado em `supabase/functions/_shared/mobmedical.ts` há
operações de paciente, catálogo, agendamento, consulta e PA, mas não há um
contrato de callback/consulta de histórico que, sozinho, prove a conclusão da
PA. A existência de `consultationHistory` também não autoriza inventar shape,
endpoint de polling, status terminal ou vínculo com o attempt.

## Roteiro de canário sintético, sem acionamento

Este roteiro prepara a aceitação; ele não deve ser executado contra provider
real, paciente real, WhatsApp, OTP, cobrança ou produção nesta etapa.

1. Fixar o SHA candidato e confirmar que o worktree está limpo; registrar
   apenas SHA, inventário e versão dos testes.
2. Criar fixtures sintéticas com tenant, produto, beneficiário, handoff,
   appointment/request, tentativa PA, `provider_reference` e referências de
   recibo que não sejam identificadores reais.
3. Rodar os testes de contrato HTTP/Edge: JWT ausente, escopo divergente,
   payload extra, HMAC inválido, timestamp vencido e URL de sessão não aprovada.
4. Simular a PA até `ACTIVE` e `UNKNOWN` usando provider fake/in-memory; guardar
   a resposta como **não terminal**. Não seguir o magic link e não chamar URL
   externa.
5. Alimentar, somente no banco local isolado, um recibo sintético do formato
   que o fornecedor deverá confirmar. Verificar que tentativa, empresa, produto,
   `consultation_code`, referência, hash e instante batem exatamente.
6. Exercitar o futuro boundary terminal da PA em modo de teste: primeiro
   término, replay idêntico, replay divergente, status `COMMIT_PENDING`,
   referência errada, timestamp anterior à tentativa e ator fora do tenant.
   Até existir caller implementado e testado, o resultado esperado do gate é
   **BLOCKED / missing authenticated caller**.
7. Simular o callback agendado com HMAC correto e incorreto, referência correta
   e incorreta, evento duplicado e evento divergente; confirmar uma única
   conclusão e nenhum receipt no mismatch.
8. Verificar a jornada correta de primeiro acesso: handoff → OTP verificado →
   conta/escopo clínico **antes da consulta**, sem liberar automaticamente
   benefício ou conclusão clínica. O receipt agendado continua obrigatório
   apenas para qualquer acesso/benefício explicitamente pós-consulta; nenhuma
   fixture deve enviar OTP/mensagem ou criar cobrança.
9. Emitir um pacote de evidências com os hashes/IDs redigidos, resultado de
   cada teste, diff de estado antes/depois e decisão `GO`, `HOLD` ou `NO-GO`.

### Gates desta tarefa e estado remoto

Esta tarefa não autoriza `EVA_CLINIC_REAL_EFFECTS`, `EVA_EXTERNAL_EFFECTS`,
envio WhatsApp/OTP, Asaas, provider live, chamadas clínicas, deploy, SQL
remoto ou qualquer canário com participante real. O estado remoto atual dessas
flags/gates **não foi consultado neste trabalho** e não deve ser inferido a
partir desta matriz. Um `accepted`, `connecting`, HTTP 200, retorno de
navegador, health-check ou link aberto também não é prova de autorização nem de
conclusão.

## Conclusão operacional

**Agendamento:** há uma trilha de callback assinada e receipt-backed que pode
ser certificada quando os dados do fornecedor e o ambiente de homologação
forem entregues.

**PA:** **NO-GO** para declaração de conclusão. O RPC
`eva_clinic_emergency_session_reconcile_finished` já protege a transição e o
replay, mas permanece interno/service-only; falta o boundary autorizado
tenant-bound e falta a prova versionada do fornecedor que esse boundary deve
validar. A próxima ação é obter esse contrato exato e implementar/testar o
boundary em uma tarefa própria; esta matriz não cria a API, não altera
migration e não autoriza efeitos externos.
