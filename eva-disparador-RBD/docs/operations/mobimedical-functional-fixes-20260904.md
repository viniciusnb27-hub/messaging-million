# MobiMedical — primeira etapa de correções funcionais locais

## Atualização vigente — sexta etapa, 05/09 UTC

O usuário agora autorizou implementar e fazer deploy. Isso substitui a espera anterior por autorização de publicação, mas **não dispensa Lab, compatibilidade, CI, reconciliação de migrations ou prova do SHA**, nem autoriza cobranças, consultas ou campanhas reais sem a política correspondente. Campanhas devem permanecer pausadas. Ainda não houve commit, push, PR ou deploy desta branch.

Primeiro lote de segurança desta etapa concluído localmente:

- Destino clínico: credenciais só podem seguir para origem HTTPS aprovada pelo servidor; base com caminho inesperado, credenciais embutidas, query/hash, IP/local ou redirect é recusada. Origem padrão preservada: `https://portal.mobimedical.com.br`. Outras origens exigem `EVA_MOBIMEDICAL_ALLOWED_ORIGINS` administrada no servidor. Compatibilidade real com LSX precisa ser demonstrada antes da ativação.
- Replay clínico: migration `20260905014126_eva_clinic_replay_preproduction.sql` reautoriza o beneficiário armazenado, compara a intenção e serializa admissões por empresa. Não devolve pedido de outra intenção nem duplica comando. Fixture PostgreSQL real: `clinic_replay_fixture_32933`, 10 verificações PASS.
- Identidade SSO: migration `20260905014522_eva_profile_identity_preproduction.sql` reserva bind/rebind/unbind de `profiles.central_user_id` ao serviço autenticado; edição ordinária de nome/e-mail continua permitida. Fixture real `profile_identity_fixture_33776` PASS. Consulta agregada remota somente leitura: 10 perfis vinculados, 2 sem identidade canônica correspondente e nenhum mismatch entre correspondências não nulas. A correção não reescreve esses registros históricos.
- Academy: migration `20260905014218_eva_academy_security_preproduction.sql` preserva suspensão e revogação, inclusive no conflito de emissão; curso/módulo/aula publicados e vínculo ativo são exigidos. Cache segmentado por usuário e empresa, UI distingue certificado revogado. Threshold/MAX e histórico permanecem. Fixture `academy_security_fixture_35441` PASS, com controles positivos de certificado ativo e negativos de membership removida.

Provas integradas do primeiro lote: **1.181 testes em 255 arquivos PASS**, build web/servidor PASS, TypeScript PASS e `git diff --check` PASS. Deno 2.9.6 validou os helpers clínicos/financeiros e o grafo real de imports de `eva-clinic-appointment`, sem executar provider. PostgreSQL é uma fixture mínima de contrato, não certificação do schema completo/RLS/PostgREST. Os três contêineres descartáveis foram removidos, eliminando somente dados sintéticos recriáveis pelos runners.

O limite de agentes impediu um novo revisor totalmente fresco; o integrador realizou uma revisão separada e solicitou revisão read-only cruzada de destino/SSO a agente existente. Não anunciar revisão independente fresca ou fechamento formal no scanner.

Nova lane em andamento sob capsule local versionada: autorização de comissão, opt-out pelo telefone efetivo nos dois consumidores WhatsApp e confinamento de simuladores a dryrun. Não tratar a evidência anterior como validação automática dessas mudanças posteriores.

**Bloqueios de operação ponta a ponta:** configuração clínica de planos vazia e zero bindings clínicos verificados na consulta atual; currículo oficial MobiMedical ainda não localizado; correlação privada Asaas conta/empresa/webhook e processamento financeiro-benefício ainda não concluídos; identidade do paciente, quotas e sessão no domínio MobiMedical sem contrato suficiente. Também restam achados internos de dispatch/aprovação, isolamento inbound e escopo comercial/conversas. Testes verdes deste lote não significam plataforma inteira pronta.

## Atualização integrada — quinta etapa, 05/09 UTC

Três agentes reutilizados, arquivos separados e revisão do integrador. Sem publicação ou efeitos reais.

- Asaas: handler injetável autentica antes do corpo, limita tamanho, normaliza e persiste em inbox; **75 testes** financeiros. Ainda falta binding privado de conta/empresa/segredo, endpoint e processador canônico; não é financeiro pronto.
- Lead Vault: paginação somente da amostra carregada e proteção contra respostas/erros/toasts de cliente antigo após troca; **7 testes** de corrida/paginação. Proveniência real por operação e paginação da base inteira continuam pendentes.
- Academy: migration forward `20260905012408_eva_academy_preproduction_content_contract.sql`; `content_text` publicado, leitura sem nota inventada, negação de score autoritativo do cliente, membership/suspensão/conteúdo ausente verificados. Threshold/MAX/histórico preservados; avaliações não disponíveis sem contrato oficial. Runner `verify-academy-content-local.mjs` passou com funções reais no PostgreSQL descartável, database `academy_content_fixture_28880`; contêiner removido com dados somente sintéticos.
- `eva-changed` corrigido para considerar committed/staged/unstaged/untracked. **6 testes** em Git descartável. Não interpretar zero de branch diff como candidato sem alterações; análise real agora exige certificação completa.
- Fontes EVA/Notion/Éden e dependências não localizadas documentadas em `mobimedical-source-reconciliation-20260905.md` e `lsx-source-crosscheck-20260905.md`.

Validação integrada da rodada: **1.153 testes/253 arquivos PASS** na execução completa; após as últimas alterações, **20 testes/3 arquivos PASS** direcionados. Contagens se sobrepõem e não devem ser somadas. Build cliente/servidor PASS; TypeScript PASS; ESLint sem erros, aviso Fast Refresh preexistente Academy. O novo warning LeadVault foi corrigido e o agente reexecutou 7 testes e lint sem warnings.

Segurança: scanner da base limpa finalizado e selado, **23 achados (6 médios, 17 baixos)**. Registro integral e artefatos em `mobimedical-security-findings-register-20260905.md`. Nenhum achado fechado por esta rodada; scan não inclui mudanças locais. Continuam pendentes certificação direta/revogação/cache/RLS Academy e outros caminhos de segurança. **NO-GO de operação end-to-end permanece**, independentemente dos testes verdes. Nenhum currículo, regra de plano ou vínculo de conta foi inventado.

Data: 04/09/2026. Base: `6c715213faa63392cfcd6cf24aa73624351c7074`.
Branch: `codex/mobimedical-functional-fixes-20260904`.

## Entregue nesta etapa

- Automatrícula Academy omite `p_user_id` para que a função SQL existente use `auth.uid()`.
- Falhas de matrícula, conclusão de aula e emissão de certificação aparecem em português, com `role=alert`, sem expor mensagem interna. Botões mostram operação pendente.
- Lead Vault salva/lista/restaura filtros em memória da tela; não armazena contatos/resultados, não cria campanha nem persiste no backend. O estado é descartado ao sair/recarregar ou mudar o contexto de usuário/empresa/cliente.
- Preset não anuncia sucesso se leitura falhar. Contagem/preset não afirmam modo DEMO indiscriminadamente; provenance global e paginação permanecem para a próxima implementação.
- Novos testes comportamentais do hook, feedback e ações de segmento. Nenhum teste existente foi removido ou enfraquecido.

## Verificação

- 10 arquivos direcionados, **28 testes PASS**, incluindo os três novos arquivos (9 testes novos).
- TypeScript `tsc --noEmit`: PASS.
- ESLint dos seis arquivos de código/teste: 0 erros; um warning de Fast Refresh no export utilitário já existente em AcademyNativeV11Page. Não foi silenciado.
- Build cliente/servidor Vite: PASS. Avisos existentes sobre chunks maiores que 500 kB e import estático/dinâmico de ExecutiveCockpit foram preservados.
- `git diff --check`: PASS.
- Gate superior Business OS e formatação completa após as mudanças: PASS; integridade de 36 componentes validada, sem equivaler a homologação de negócio.
- PostgreSQL 17 isolado, sem rede/portas, usando corpo original de `eva_academy_enroll` e fixtures mínimas: NULL explícito reproduz erro NOT NULL; parâmetro omitido matricula usuário autenticado; repetição não duplica; matrícula de outro usuário é negada; usuário anônimo é negado. Transação revertida e contêiner descartável removido. Não é teste completo de RLS/PostgREST nem de todas as migrations.

## Segurança operacional e limites

Nenhum deploy, commit, push, migration remota, segredo, matrícula real, pagamento ou envio foi realizado. Nenhum banco Freemobi ou Lead Vault existente foi alterado. A base separada usada pelo Deep Scan foi preservada.

Esta entrega fecha somente os reparos locais A01/A02/L01/L02 do plano funcional. Não fecha checkout, financeiro/provisionamento ponta a ponta, conteúdo/avaliação Academy, dependentes, agenda, sala MobiMedical, proveniência completa, paginação ou ativação operacional.

A segurança profunda e a homologação autenticada continuam pendentes; não declarar plataforma 100% pronta. Antes de publicar, integrar a branch com base atual conferida e cumprir os gates de release, autorização e prova de produção.

## Segunda etapa local — clínica e contrato financeiro

Três agentes trabalharam em arquivos separados; o integrador revisou os diffs e executou juntos os cinco arquivos novos de testes: **32 testes PASS**, incluindo 18 de data/fuso e 5 de solicitação clínica. `tsc --noEmit` e `git diff --check` passaram após a integração inicial.

- O horário clínico é convertido usando `America/Sao_Paulo` via IANA/Intl antes das chamadas ao provider. Datas impossíveis e horários inexistentes/ambíguos são rejeitados. A consulta local usa o instante validado; não depende do fuso do servidor.
- Portal informa que registra uma solicitação, sem prometer confirmação ou recheck automático. A mutation não repete automaticamente, e falhas lógicas/UNKNOWN retornadas pelo helper não são tratadas como sucesso.
- Contrato financeiro detalhado em `mobimedical-finance-wiring-contract-20260904.md`: reutilizar o livro canônico, criar integração de recibo Asaas própria e ligar benefício/provisionamento. O recibo `internal_eva` não representa recebimento Asaas. O documento é especificação, não implementação financeira concluída.

### Bloqueio confirmado por revisão estática: duplicação do commit clínico

A RPC `eva_clinic_provider_reconcile` da migration `20260818191520_eva_clinic_provider_reconciliation.sql` atualiza pelo ID sem comparar o estado anterior. O handler faz AVAILABILITY_CONFIRMED e COMMIT_PENDING antes de criar consulta. Duas requisições podem alcançar o provider; replay de CONFIRMED/UNKNOWN também pode reabrir o fluxo. A unicidade da solicitação não garante unicidade do efeito externo.

**Ainda não corrigido nesta etapa.** Próxima alteração necessária: migration forward com transições condicionais e claim atômico exclusivo; o handler só chama provider com claim adquirido. Recheck deve preservar estados terminais; CONFIRMED retorna recibo, UNKNOWN/PENDING não repetem efeito. Validar em banco descartável com provider fake: concorrência faz exatamente uma chamada; replays CONFIRMED/UNKNOWN e recheck terminal fazem zero. Não usar apenas mutex em memória nem teste textual como prova de resolução.

Nenhuma nova migration foi criada/aplicada nesta etapa, nenhum gate externo foi habilitado e nenhuma consulta/cobrança foi executada. As provas são locais; não comprovam execução em Edge Runtime nem operação autenticada em produção.

## Terceira etapa local — claim clínico atômico implementado

Esta atualização substitui o status "ainda não corrigido" de C02 acima **somente no candidato local**. A base auditada e produção continuam intactas.

- Migration forward `20260905004108_eva_clinic_atomic_commit_claim.sql`, nome gerado pelo CLI Supabase 2.116.0: coluna de tentativa na autoridade existente, RPC de claim exclusivo e RPC de conclusão com ownership da tentativa. Nenhuma migration histórica foi editada.
- `SELECT ... FOR UPDATE` serializa a reserva. Somente AVAILABILITY_CONFIRMED sem tentativa pode entrar em COMMIT_PENDING. A RPC antiga não pode mais fazer commit/conclusão nem rebaixar estados terminais.
- Conclusão exige tentativa correta; CONFIRMED exige referência e consulta. Repetição idêntica não cria evento duplicado; resultado conflitante é negado.
- Handler real só chama provider quando ganha claim; replay CONFIRMED/UNKNOWN/PENDING/REJECTED não chama nem disponibilidade. Payload sem referência, falha lógica explícita ou recibo de conclusão inválido não anuncia sucesso. Falha após possível efeito mantém UNKNOWN/PENDING sem retry automático.
- Recibos enviados ao cliente não expõem tentativa. A tentativa é fencing de execução, não credencial: as RPCs de escrita permanecem restritas ao serviço. Grants de usuário não foram ampliados.

### Prova de banco isolada

`scripts/verify-clinic-claim-local.mjs` executado pelo agente e pelo integrador, usando o corpo real da migration no PostgreSQL 17 descartável, rede `none`, sem portas/bind mounts. Última prova integrada: database sintético `clinic_claim_fixture_21870`.

PASS: duas conexões concorrentes geram CLAIMED + IN_PROGRESS; tentativa incorreta negada; recibo obrigatório; conclusão idempotente; conflito e status nulo negados; claim antes da disponibilidade negado; caminho disponibilidade/claim/UNKNOWN preservado; estados terminais não reabrem; caminho legado COMMIT_PENDING negado; anon/authenticated e service sem JWT role negados; eventos não duplicados. Fixture contém CHECK dos estados e FK da consulta, mas não representa todas as dependências/RLS/PostgREST da EVA.

### Promoção futura e pendências explícitas

Validação integrada final desta etapa: **76 testes em 16 arquivos PASS**, incluindo os 15 testes novos de commit clínico; TypeScript PASS, ESLint dos arquivos desta etapa PASS, `git diff --check` PASS e gate superior Business OS/formatação PASS. O contêiner `eva-clinic-claim-20260904` foi parado e removido automaticamente; somente dados sintéticos descartáveis foram eliminados. Não houve novo build web nesta etapa de backend (o build anterior é evidência da etapa anterior), nem validação Deno remota, auditoria profunda concluída ou deploy.

Antes de qualquer publicação autorizada: reconciliar migration history e versão remota; gates clínicos desligados e chamadas antigas já em voo drenadas; aplicar migration forward antes do handler; validar schema completo/Edge Runtime e perfis autenticados. Só depois considerar canário autorizado. A ordem dos arquivos sozinha não interrompe handler antigo que já iniciou efeito.

UNKNOWN e COMMIT_PENDING abandonado exigem reconciliação explícita: não foi criado executor de recuperação automática. Financeiro cobrança/recibo/benefício/provisionamento, dependentes, sala, Academy conteúdo/avaliação e integração dos caminhos clínicos legados continuam pendentes. Nenhuma entrega desta seção comprova a plataforma inteira pronta.

## Quarta etapa local — recepção durável de eventos Asaas

Normalizador, helper de ingestão e RPC/inbox privada implementados. Detalhes e pré-condições em `mobimedical-finance-wiring-contract-20260904.md`. Migration nova `20260905005132_eva_finance_asaas_event_inbox.sql`, gerada pelo CLI; sem aplicação remota.

**141 testes em 18 arquivos PASS**, incluindo 51 de normalização Asaas e 14 do helper de inbox. TypeScript e ESLint da etapa PASS. Normalização decimal não arredonda subcentavos; números grandes cuja precisão de centavos pode se perder em IEEE-754 são recusados (representação decimal string continua validada até centavos inteiros seguros).

Runner `scripts/verify-asaas-inbox-local.mjs` validou em PostgreSQL descartável: duas conexões concorrentes → uma linha/mesmo ID; replay permanece PENDING_PROCESSING; conflito de conteúdo/empresa negado; conta diferente independente; tipos inválidos/PII extra recusados pela RPC; grants diretos negados; somente serviço autenticado chama a RPC. Também executou a cadeia real payload sintético → normalizador → helper → RPC → persistência, com valores exatos, referência com apóstrofo e exclusão de campos pessoais extras.

Isso **não** é webhook público autenticado nem lançamento financeiro: não há saldo, recebível, benefício, estorno ou cadastro LSX automático nesta etapa. O recebimento fica pendente até implementar o processador canônico e sua correlação. A política vigente encontrada não define evento liberador, quota/validade ou inadimplência por plano; nenhuma regra foi inventada. Pré-condições de publicação/autenticação de conta e aprovação de políticas permanecem explícitas no contrato financeiro.
