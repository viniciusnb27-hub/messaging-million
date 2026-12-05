# Segurança — registro dos achados recebidos

Relatório selado do Deep Security Scan, ID 6868e491-223c-44a2-8d08-385b916a70ec. Base auditada: `6c715213faa63392cfcd6cf24aa73624351c7074`, worktree final-readiness intacto. As mudanças não commitadas do worktree functional-fixes não fazem parte desse scan.

Resultado do scanner: **23 achados: 6 médios, 17 baixos**. Nenhum foi fechado neste registro. Não é comprovação de exploração em produção nem nova classificação independente dos achados.

Cobertura declarada pelo scanner: complete, includePaths [.], sem exclusões/deferred; 11 revisões independentes concluídas. A lista de surfaces no coverage está vazia: a declaração agregada não substitui matriz manual de todos os botões, RLS ou E2E. TAC consultado anteriormente: not_granted, sem grants; finalização retornou artefatos disponíveis nesta sessão.

## Artefatos canônicos

Scan ID `6868e491-223c-44a2-8d08-385b916a70ec`; conjunto selado `6c715213faa63392cfcd6cf24aa73624351c7074_20260904T234714Z__4b0f_2h`. Os artefatos `report.md`, `findings.json`, `coverage.json` e `scan-manifest.json` pertencem ao serviço de scan e foram disponibilizados em diretório temporário do Mac. Não são dependências de build nem estão incluídos neste checkpoint Git. Não usar caminhos locais antigos como prova disponível na nuvem.

O registro integral de IDs, gravidades e fronteiras abaixo é a referência portátil para retomar. Para rever o relatório bruto, recuperar os artefatos pelo scan ID no serviço, se disponível, ou refazer uma verificação focada da fonte; não afirmar que o checkpoint inclui o scan bruto. Consulte [continuidade remota](MOBIMEDICAL-REMOTE-CONTINUATION-20260905.md).

## Registro integral para execução

| ID original                  | Gravidade do scanner | Achado                                                                                         | Primeiro caminho citado                                                                             |
| ---------------------------- | -------------------- | ---------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| csf_9c1c564266ead190ba123402 | medium               | Clinic commit accepts a different patient CPF than the authorized beneficiary                  | supabase/functions/eva-clinic-appointment/index.ts:18                                               |
| csf_20778f11cf73edbfe956707a | medium               | Repeating a clinic request resets terminal state and can submit another appointment            | supabase/functions/eva-clinic-appointment/index.ts:155                                              |
| csf_48ac9ee413a0d4114ffc1930 | medium               | Agent owners can use simulator production mode outside clinical authorization gates            | supabase/functions/simulator-mobmedical/index.ts:28                                                 |
| csf_13baff56d439b371ee30730b | low                  | Suspended learners can restore Academy progress and obtain ordinary certificates               | supabase/migrations/20260818191800_eva_academy_native.sql:186                                       |
| csf_6803b181c5810cdf5559a3ce | low                  | Pending campaign jobs can send after database effect permission is revoked                     | supabase/migrations/20260808160647_eva_v11_consolidation.sql:315                                    |
| csf_3a7d86e84950baa47b1d4029 | medium               | Editing a profile identity can request another user's Academy SSO                              | supabase/migrations/20260614134515_0fd84385-2a82-433b-881f-2518b39e33d2.sql:28                      |
| csf_e85c464428f93594ce9c1819 | low                  | Direct conversation updates can bypass human-owner and return-to-AI controls                   | supabase/migrations/20260614134515_0fd84385-2a82-433b-881f-2518b39e33d2.sql:171                     |
| csf_24f92bdd9f2bef714c431c81 | low                  | A seller can change commercial attribution on another seller's lead                            | supabase/migrations/20260901220000_seller_supervisor_forward_scope_and_conversation_control.sql:605 |
| csf_b1bcf89c9618f702eb4f13f1 | low                  | One finite clinic entitlement can authorize multiple distinct bookings                         | supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql:332                        |
| csf_85ee90b8178ed34322aaea4a | medium               | Inbound clinical actions use a sender's unverified CPF to mutate provider records              | supabase/functions/\_shared/leadExtractor.ts:30                                                     |
| csf_9dd75dc05a21931d2c0094bb | low                  | Campaign owners can bypass independent approval through direct updates                         | supabase/migrations/20260718153950_unified_campaign_manager.sql:78                                  |
| csf_32ddc7306711d5122cc0e6af | low                  | Learners can clear suspension and restore revoked nonprivileged certificates                   | supabase/migrations/20260818191800_eva_academy_native.sql:128                                       |
| csf_dfee1672b9f30e5c65702ffb | low                  | Reporting-only commercial role can close commission periods                                    | supabase/migrations/20260808160915_eva_v11_sales_commission_engine.sql:299                          |
| csf_aa92817a3706cc14a3954ec6 | medium               | Agent owners can redirect a hidden clinic credential to their own server                       | supabase/migrations/20260712170000_secure_public_simulator_and_agent_credentials.sql:248            |
| csf_26a5fda3436255b9e19e714a | low                  | Idempotency replay returns another beneficiary's clinical request without authorizing that row | supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql:332                        |
| csf_aa53d956ff8c2530e1394cf7 | low                  | Campaign ownership checks preserve privileged access after tenant membership is revoked        | supabase/functions/email-campaigns/index.ts:119                                                     |
| csf_14ccab8e706ace3eeff7446c | low                  | Email test outbox bypasses the central email effect stop                                       | supabase/functions/email-campaigns/index.ts:397                                                     |
| csf_027c5254300aa707ae0f727b | low                  | Self-service commission preview bypasses tenant membership for plan and seller data            | supabase/migrations/20260808160915_eva_v11_sales_commission_engine.sql:153                          |
| csf_070634124e61233c2e6ac986 | low                  | Global message deduplication can cross the authenticated webhook device boundary               | supabase/functions/\_shared/inbound.ts:146                                                          |
| csf_f9685750941349429d3a7eff | low                  | Editing contact hashes can bypass recipient opt-outs                                           | supabase/migrations/20260614134515_0fd84385-2a82-433b-881f-2518b39e33d2.sql:231                     |
| csf_575202aac6065e4a7a497809 | low                  | Academy can display a previous account's cached learning records after account switching       | src/lib/eva/academy.ts:71                                                                           |
| csf_eeb5982c1f9f1bb39202ca37 | low                  | Company members can read unpublished Academy modules and lessons directly                      | supabase/migrations/20260818191800_eva_academy_native.sql:262                                       |
| csf_89f3d1a55054eda3bfb65074 | low                  | Revoking campaign approval leaves later recipient dispatch authorized                          | supabase/migrations/20260808160647_eva_v11_consolidation.sql:350                                    |

## Relação com o candidato local

Atualização 05/09 UTC: os status abaixo são **remediações locais**, não fechamento no scanner ou prova de aplicação em produção. O relatório selado continua sendo da base anterior às mudanças.

| Fronteira                                                     | Evidência local atual                                                               | Limite restante                                                         |
| ------------------------------------------------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| Destino de credenciais (`csf_aa92817a...`)                    | allowlist HTTPS server-side e redirect recusado; testes e Deno PASS                 | Origem efetiva aprovada e homologação LSX                               |
| Replay de pedido (`csf_26a5fda...`)                           | intenção/beneficiário reautorizados, lock por empresa; 10 checks PostgreSQL PASS    | Schema completo e migração remota                                       |
| Identidade SSO (`csf_3a7d86e...`)                             | bind/rebind/unbind só serviço com JWT; controles legítimos PASS                     | Duas referências históricas sem identidade canônica não foram alteradas |
| Academy suspensão/revogação (`csf_13baff...`, `csf_32ddc...`) | funções reais negam emissão/restauração indevida, incluindo upsert concorrente      | Certificação no schema completo e currículo oficial                     |
| Academy cache/rascunhos (`csf_575202...`, `csf_eeb598...`)    | chave por usuário/empresa e políticas de publicação; fixture positiva/negativa PASS | Smoke autenticado remoto após release                                   |

Suíte completa deste snapshot: 1.181 testes/255 arquivos PASS; build cliente/servidor PASS. Não somar contagens das execuções direcionadas. Comissão, opt-out e simulador entraram em lane posterior: não estão cobertos por esta contagem até nova execução.

As notas históricas abaixo descrevem o ponto de partida e são substituídas, para as fronteiras acima, por esta atualização:

- Repetição de commit clínico: claim atômico e estados terminais foram implementados e testados localmente; ainda não houve fluxo formal de verificação/fechamento do achado.
- Academy: bloqueio de suspensão na completion e negação de novas notas autodeclaradas estão na migration candidata. Não resolve por si certificação direta, revogação, cache por conta ou leitura direta de rascunhos.
- Demais achados permanecem pendentes de correção/verificação. Nenhum é descartado por estar classificado como baixo.
- Maior prioridade operacional: identidade autorizada do paciente, caminhos clínicos alternativos, destino das credenciais, identidade SSO e continuidade dos gates de envio. Ordem é planejamento de produto, não nova classificação de explorabilidade.
- Cada correção deve ter arquivos disjuntos, testes negativos e prova de compatibilidade. Não alterar migrations históricas. Não testar os caminhos vulneráveis com pacientes, contas ou mensagens reais.

## Uso medido informado pelo scanner

Fonte codex_rollout, coverage complete: total **147700299 tokens**, entrada **146888627**, entrada em cache **139678336**, saída **811672**, reasoning output **47127**, 70 threads. Valores são os contadores retornados pelo serviço, não estimativa nem custo monetário; o agregado inclui trabalho interno do scanner.
