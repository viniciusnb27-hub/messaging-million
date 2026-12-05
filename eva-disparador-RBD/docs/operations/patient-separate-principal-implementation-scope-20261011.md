# Escopo de implementação: principal paciente separado

**Estado atualizado em 2026-10-11:** implementação local em andamento na branch `codex/patient-separate-principal-20261011`, com migrations CLI `20261011032235` (core) e `20261011032236` (consumidores). Ainda não validada integralmente em banco isolado nem publicada. O texto abaixo preserva o plano inicial; não é evidência de conclusão. Este plano complementa [o desenho de arquitetura de 2026-10-10](patient-separate-principal-design-20261010.md).

**Decisão posterior do titular:** autorizada a exceção restrita de autoaprovação do próprio vínculo paciente no command `patient.principal.bind`. O ator precisa ser exatamente a identidade canônica, continuar C-Level autorizado na empresa e confirmar explicitamente a exceção com motivo próprio. A policy privada versionada e o recibo registram esse modo; o principal paciente nunca pode aprovar. A decisão continua `PENDING` até prova OTP nativa recente. Não se altera a proibição de autoaprovação financeira, de permissões ou de releases. Ver o contrato de segurança atualizado em [Security and Trust, seção 4.3](../eden/EDEN-EVA-SECURITY-AND-TRUST-FINAL-20260818.md). Produção, associação real e envio permanecem gates separados.

**Base e validade:** inventário inicial em HEAD `3730b5f1df5b12a747d7c04843bffccc559d5e7e`. O integrador concluiu o fetch pelo GitHub Desktop e verificou `origin/main` em `d67de410ef33d89d281f7d02286e78faa9d08213`, com árvore idêntica à base do inventário; o pacote foi separado na branch `codex/patient-phone-whatsapp-readiness-20261011`. O gate superior e o gate de formatação passaram localmente, mas não são validação técnica desta proposta nem autorização para deploy, envio de OTP ou associação em produção.

## Resultado pretendido

Manter CPF e todos os papéis/perfis/vínculos administrativos existentes na identidade canônica. Reaproveitar somente o Auth user candidato paciente já existente, depois de validar suas quatro reservas de autorregistro expiradas e completar prova nativa recente. Criar uma relação privada patient-only entre esse principal e a identidade canônica/CLIENT existente. O CPF continua apenas em `eva_identity_profiles` canônico; a associação privada é a resolução/alias usada no login CPF. Não se cria segunda pessoa CRM nem se grava CPF no profile paciente.

Nenhuma ativação clínica, acesso financeiro, entitlement, consumo de trial, prontuário ou chamada ao provider resulta apenas da reserva ou do comando C-Level. O único estado autorizado por esse comando é `PENDING` até OTP nativo, sessão pós-reserva e finalização íntegra.

## Factpack de partida e pré-condições

Factpack targeted de produção compartilhado pelo root: o Auth candidato é distinto do principal canonical admin; telefone confirmado; `profile_count=0`, `membership_count=0`, `patient_auth_account_count=0`, `registration_reservation_count=4`, `registration_states=[EXPIRED, EXPIRED, EXPIRED, EXPIRED]`, CPF nulo. A evidência não inclui nem prova, por si só, qual reserva pertence ao user, ausência de todas as outras classes de conflito, posse atual do canal, consentimento da nova associação ou autorização para ativá-la. Não colocar IDs pessoais/CPF/telefone/segredos neste plano.

Antes de materializar qualquer reserva de execução, um novo snapshot read-only e mascarado precisa reconciliar cada reserva expirada com o candidato por `user_id` e metadados server-side de reservation/challenge, e fechar as verificações de `auth.users`, `profiles`, `eva_identity_profiles`, `user_roles`, `crm_empresa_members`, `eva_patient_auth_accounts`, `eva_client_auth_links`, challenges/reservas ativos, ban/status, bindings existentes e conflitos de empresa/CLIENT. Contagem quatro ou estados expirados não autorizam reaproveitamento. Qualquer ambiguidade falha fechada para revisão humana.

## Implementação proposta, em uma migration forward-only e um command flow

### 1. Modelo privado e binding

Criar tabela privada, nome provisório `private.eva_patient_principal_bindings`, com FKs `canonical_identity_user_id -> eva_identity_profiles.user_id`, `patient_auth_user_id -> auth.users.id`, `empresa_id`, `client_id`, `status`, `registration_challenge_id`, `native_session_id`, `phone_verified_at`, `created_by`, `reason_code`, timestamps e campos de revogação. Estado inicial sempre `PENDING`; somente finalização server-side pode mudar para `ACTIVE`; estados `SUSPENDED` e `REVOKED` negam imediatamente.

Armazenar CPF apenas no perfil canônico, nunca no binding ou no profile paciente. Para login CPF, um resolver privado faz lookup por CPF validado para exatamente um `canonical_identity_user_id` e, através de binding ativo, retorna somente o `patient_auth_user_id`; respostas externas não enumeram se CPF/candidato/binding existe. Não implementar alias em `eva_customer_identity_aliases`, não criar CPF duplicado, não apontar `legacy_central_user_id` nem introduzir fallback em `private.eva_resolve_profile_user_id`.

Índices/constraints devem impedir dois bindings ativos para o mesmo principal/empresa/CLIENT e qualquer binding concorrente que conflite com o vínculo CRM canônico. A transação final bloqueia identity, CLIENT, reservas e binding anterior. Estado expirado/suspenso/revogado não é reativado por UPSERT. A cardinalidade é uma identidade canônica + um principal paciente + uma empresa + um CLIENT neste primeiro corte; dependentes e múltiplas clínicas ficam fora.

RLS habilitada, sem SELECT/INSERT/UPDATE/DELETE para `anon` ou `authenticated`. Grants apenas para RPCs explicitamente necessários; funções `SECURITY DEFINER` com `search_path` fechado; helpers `private` sem grants públicos. Nenhum service-role genérico do browser.

### 2. Command C-Level: decisão pendente auditável

Adicionar command catalog de alto risco para a associação de principal paciente, com aprovação C-Level, capability `org.manage` na empresa ativa, membership/perfil operacional ativo e razão obrigatória. O preview devolve candidato mascarado, cliente/empresa escopados, blockers e fingerprint; nunca CPF/telefone em claro. A confirmação exige mesmo-pessoa explicitamente marcada, fingerprint vigente, reason (mínimo definido pelo contrato), idempotency key UUID ligada ao ator e locks por canonical identity, candidato, empresa/CLIENT e chave.

O command/ledger grava recibo imutável em estado **`PENDING`**, sem conceder acesso e com `externalEffects=false`. Replay idêntico pelo mesmo ator retorna o recibo; ator/payload/chave divergentes, fingerprint obsoleto ou associação preexistente conflitiva falham fechados. Logs e eventos incluem UUIDs, decision/challenge references e reason code, sem CPF, telefone, código OTP, token ou segredo. Reutilizar o RPC `eva_clinic_auth_reconcile_confirm` diretamente não é aceitável: ele cria `eva_client_auth_links`, exige actor-paciente já elegível e não representa esse estado pendente.

### 3. Reserva, hook Auth e prova nativa

Depois da revisão read-only das quatro reservas expiradas, criar uma reserva nova, dedicada ao propósito `PATIENT_SEPARATE_PRINCIPAL_BINDING`, ligada à decisão `PENDING`, ao user candidato e ao escopo exato. Reutilizar estruturas e limites operacionais do registro nativo onde forem compatíveis, mantendo transições separadas por purpose; não editar as quatro reservas históricas nem reutilizar uma reserva expirada como prova atual. O hook de criação/registro Auth deve aceitar apenas o candidate e a reserva exata, manter todo o estado em pending e negar contas com qualquer profile, identity profile, papel, membership, patient account, client link, banimento ou reserva incompatível.

O challenge, OTP e sessão têm que identificar exatamente o mesmo candidate, reserva/purpose e empresa. Exigir sessão Auth nativa criada **depois** da reserva (`auth.sessions.created_at >= reservation.created_at`) e persistir o `session_id`/receipt verificado server-side antes da finalização. OTP e sessão são provas de posse/autenticação atuais, não substituem a decisão C-Level e não concedem autorização sozinhos.

No wrapper de entrega ambígua (`20261008170533_eva_patient_registration_ambiguous_delivery_verify.sql`), qualquer suporte a esse purpose deve ser uma branch nova, isolada e explicitamente condicionada ao purpose/binding reservation e aos controles da mesma reserva. A branch de recuperação por OTP existente é para registro pendente com `auth.users.phone_confirmed_at IS NULL`, reserva de registro nativo exata, metadado Auth/challenge, recibo outbox `delivery_unknown`, contadores/lease, rota e ausência de rows correlatas (`:26-86`). Se necessário ao purpose novo, reaproveitar somente a disciplina de lease/verificação da branch, sem relaxar ou substituir seu predicado original, sem aceitar outro purpose nela e sem mudar sua guarda antiga. Para o candidate já `phone_confirmed_at` confirmado, usar o fluxo nativo de OTP/sessão que autentica esse mesmo Auth user; não simular `phone_confirmed_at IS NULL`, não chamar a branch antiga como bypass e não reescrever a confirmação Auth. Se confirmação/session nativa não puder provar candidate e reserva, permanecer `PENDING` e bloquear.

### 4. Finalização atômica sem alterar CRM/admin

Um RPC final `SECURITY DEFINER` revalida C-Level receipt `PENDING`, reserva nova e não expirada, OTP/session receipt nativo e posterior à reserva, telefone/Auth status, canonical CPF unique, cliente/empresa/fingerprint, consentimento/decisão, unicidade e ausência de conflito. Em **uma transação**, ele:

1. Materializa somente o `profiles` e `eva_identity_profiles` mínimos do patient user com `eva_role='client'`, origem específica, `cpf_digits=NULL` e telefone/e-mail compatíveis com Auth; adiciona apenas o papel `client`, sem membership empresarial.
2. Ativa o binding privado (`PENDING -> ACTIVE`) e confirma a reserva/command/event receipts de forma idempotente.
3. Registra o vínculo canônico por FK, sem copiar CPF e sem alterar Auth/profile/roles/membership/`eva_identity_profiles` do admin.

Não invocar `eva_patient_self_registration_bind_account` nem `private.eva_patient_plan_scope(...,true)` nesse finalizer: os fluxos existentes podem gravar `eva_client_auth_links`/criar lead CRM. O novo fluxo não insere, atualiza, substitui ou reativa `eva_client_auth_links`, `crm_leads`, provider bindings ou finanças. A falha de qualquer validação mantém o command/binding sem acesso, sem escrita parcial e com retry apenas via mesmo idempotency key/reserva válida.

### 5. Eligibility, scope e session gate fail-closed

Atualizar `private.eva_patient_auth_eligible` e `private.eva_patient_auth_scoped` para reconhecer o novo patient principal somente quando binding correspondente `ACTIVE`, user estritamente patient-only, profile Auth ativo/confirmado, status não banido e empresa/produto/CLIENT válidos. CPF é obtido pelo canonical FK apenas em helpers protegidos. Pending, suspended, revoked, reserva incompleta, challenge/session inválido ou associação ambígua nunca passam elegibilidade/scope.

Atualizar `private.eva_patient_auth_session_allowed` para negar o user ligado a binding `PENDING`, `SUSPENDED` ou `REVOKED` **mesmo que ainda não exista `eva_patient_auth_accounts`**. Essa checagem precede qualquer caminho legado que retorne `true` para user fora da população atual; preservar o cutover legado para os demais usuários e negar sem fallback se o user foi classificado/reservado para principal separado. Ativo continua exigindo o proof/device e a sessão atual já exigidos hoje. Revogação do binding revoga dispositivos/challenges/sessões associados sem suspender o principal admin.

### 6. Pontos de código fechados para revisão/alteração

Contrato de cada caller: receber `auth.uid()` real; autorizar paciente só via binding `ACTIVE` com `empresa_id`, product e CLIENT exatos; resolver canonical CPF dentro do servidor; manter verificações independentes atuais de entitlement, relação, pagamento, aprovação e capability staff; nunca converter canonical user em ator paciente.

- **CPF resolver e login:** `private.eva_patient_auth_resolve_identifier` + `private.eva_patient_auth_command_pre_verified_identity` (renomeada em `20261005152216_eva_patient_verified_identity.sql:24-29`) e a cadeia de wrappers `20261005013511_eva_patient_registration_native_session.sql`, `20261008170533_eva_patient_registration_ambiguous_delivery_verify.sql`, `20261008081046_eva_patient_cpf_login_binding.sql`. O resolver deve mapear canonical CPF -> binding ativo -> patient Auth user; nenhum CPF no profile patient. PIN/OTP conferem a identidade canônica via binding, sem transferir CPF.
- **Auth gates:** `private.eva_patient_auth_eligible`, `private.eva_patient_auth_scoped`, `private.eva_patient_auth_session_allowed`; state machine de device/session e comando de registro/verify. Asserção ativa obrigatória e negação pré-conta para pendente/suspenso/revogado.
- **Resolução clínica self:** `private.eva_current_client_id`, `private.eva_clinic_exact_self_actor`, `public.eva_clinic_patient_self_context`; só o principal paciente binding ativo recebe exato CLIENT self. Canonical admin não ganha self context por CPF coincidente.
- **Plan scope/CPF mutável:** `private.eva_patient_plan_actor`, `private.eva_patient_plan_scope`, `public.eva_patient_plan_identity_confirm`, `public.eva_patient_plan_prepare`, `public.eva_patient_plan_checkout_command`, resume/subscription callers (`20261007053601_eva_patient_plan_checkout_dependents.sql`, `20261007170603_eva_mobimedical_plan_lsx_catalog_v2.sql`, `20261007193327_eva_patient_monthly_subscription_lifecycle.sql`). `identity_confirm` hoje escreve `cpf_digits` no profile paciente e exige CPF único ali; converter para resolver canônico sem qualquer CPF write ao patient profile. `plan_scope(materialize=true)` hoje pode criar CLIENT/link; o binding ativo deve devolver escopo sem CRM writes.
- **Demais superfícies de paciente:** onboarding/readiness (`eva_clinic_native_patient_onboarding_context`, register/reconcile e `eva_clinic_patient_self_context`), trial (`eva_patient_clinic_trial_eligibility/prepare/status`), paid access (`eva_patient_clinic_paid_prepare/status`), patient/company pending requests, clinical/financial sync, client payment snapshot e trial/subscription worker/auth callers nos migrations `20260908143725`, `20260914190000`, `20261007174626`, `20261007050310`, `20261007193930`, `20261008130534`, `20261007193327`. Fechar a árvore por `rg`/call graph no SHA efetivo antes de codificar e garantir que todos os RPCs verificam binding ACTIVE; nenhuma superfície financeira ou provider ganha nova autoridade.
- **Resolução de usuário genérica:** proibido introduzir binding/alias no `private.eva_resolve_profile_user_id`, resolvers globais de perfil, Customer360 alias, CRM alias table ou `legacy_central_user_id`. Identidade paciente só é resolvida pelo helper privado e purpose-specific deste fluxo.

Não ampliar para outros consumers fora da árvore fechada sem revisar aprovação e scope. Nenhuma migration deve ser criada enquanto revisão Astra não confirmar assinatura/definer/grants/wrappers exatos no main pós-fetch.

## Testes negativos que bloqueiam merge

1. Baseline sintético do admin permanece idêntico: Auth user/phone/confirmation/metadata, profile, identity com CPF, roles, capabilities, memberships, client links, sessions operacionais e acessos. Finalizar binding não altera esses dados.
2. Candidate ligado a qualquer `profiles`, identity profile, role, membership, patient account, client link, banimento, Auth conflict, binding ativo/inativo incompatível ou reserva que não seja exatamente reconciliada é recusado; as quatro reservas expiradas continuam imutáveis.
3. C-Level ausente/inativo/fora da empresa, capability insuficiente, razão inválida, preview fingerprint vencido, same-person ausente, idempotency reutilizada por outro actor/payload ou comando não aprovado não cria reserva ativa nem associação.
4. OTP incorreto/expirado/replay, purpose/empresa/user/reserva incompatível, native session anterior à reserva, sessão de outro user, callback `delivery_unknown` fora da branch exata, lease/contador vencido e `phone_confirmed_at` alterado manualmente nunca ativam.
5. Binding PENDING/SUSPENDED/REVOKED falha na elegibilidade, `scoped`, session gate, self context e todo consumidor enumerado, mesmo sem `eva_patient_auth_accounts`. Revogar bloqueia imediatamente; não degrada para as permissões antigas do canonical admin.
6. Patient user não tem CPF no `eva_identity_profiles`, não tem papel/membership além de client, não cria CRM lead/link, não vê o canonical profile ou CPF bruto nem pode enumerar/trocar binding. Resolver CPF produz apenas o patient user após vínculo ativo e OTP/session gates.
7. `eva_patient_plan_identity_confirm` nunca escreve CPF; `plan_prepare`, onboarding, trial, paid, subscription, sync e payment só usam o canonical CPF interno, binding CLIENT/empresa exatos e proteções financeiras/clínicas existentes.
8. Falha entre command/reservation/OTP/materialização/ativação não deixa rows parcialmente ativas. Corridas, retries idempotentes, revogação concorrente, delivery ambíguo e recuperação após timeout resultam em um único binding/receipt, sem janela de privilégio.

## Escopo de deploy: separado por gate

**Pacote técnico proposto, após aprovação:** uma migration forward-only com tabela/RLS/grants/command/RPCs e alterações atômicas dos helpers/callers enumerados; alterações necessárias ao Auth hook/wrapper purpose-specific apenas se compatíveis com revisão de release do hook. Testes SQL isolados, unitários de resolver/session, negativos acima e CI terminal devem passar no SHA exato. Não editar hooks ativos, secrets, rota, config de provider, jobs ou dados de produção neste pacote de código.

**Preview/release de schema/código:** validar migration em banco isolado, conciliar versão remota, preview read-only, matriz de grants/RLS e manifesto exato das funções/hook envolvidos; requer CI, revisão Astra, autorização e SHA de produção independentes. A referência informada `Gate PASS` não substitui essas evidências.

**Associação/OTP de produção:** passo distinto e explicitamente autorizado depois do deploy verificado. Reexecutar primeiro inventário read-only do candidate/reservas e fingerprint; obter decisão C-Level com razão e mesma pessoa, registrar command PENDING; somente então iniciar nova reserva purpose-bound e OTP nativo. Finalizar um binding apenas após callback/session proof e checks atômicos. Sem OTP, sem ativação; sem provider/CRM/finance write; cada eventual envio externo segue gate próprio. Preview, migration aplicada ou rota já habilitada não executam essa associação.

Até a revisão e gates acima, status é **implementação local em andamento; migrations criadas, validação técnica pendente, produção sem mudança deste pacote**.
