# Continuidade unificada — EVA / LSX / MobiMedical / Financeiro / Lead Vault / Ativação controlada

Data da conferência: 04/09/2026. Este documento é autossuficiente para continuar sem acesso ao chat original.

**Atualização vigente — 05/09 UTC:** o usuário autorizou implementar e fazer deploy. A antiga espera por autorização de publicação está superada; continuam obrigatórios Lab/CI/compatibilidade, reconciliação de migrations e prova do SHA. Campanhas permanecem pausadas, sem cobranças/consultas/envios reais nesta preparação. O candidato ainda está local, não commitado nem publicado. Consulte primeiro a sexta etapa em `eva-mobimedical-functional-fixes-20260904/docs/operations/mobimedical-functional-fixes-20260904.md` e a capsule versionada dessa lane. O scan da base já foi concluído (23 achados); as seções históricas abaixo que o tratam como pendente foram superadas. Não interpretar scan da base como validação das mudanças locais.

**Atualização funcional verificada:** consultar também `readiness-mobimedical-20260904/PLANO-EXECUCAO-VERIFICADO.md`, na mesma raiz deste arquivo. Ele registra a auditoria funcional de três agentes sobre o SHA `6c715213faa63392cfcd6cf24aa73624351c7074`, provas executadas, lacunas e correção Academy preparada. Onde houver divergência sobre estado do código, essa conferência posterior prevalece sobre relatos históricos. Não representa auditoria de segurança concluída nem autorização de produção.

**Primeira etapa de reparos implementada localmente:** worktree `eva-mobimedical-functional-fixes-20260904`, branch `codex/mobimedical-functional-fixes-20260904`: automatrícula/feedback Academy e salvamento local/sucesso condicional Lead Vault, com 28 testes, TypeScript, build e gate superior passando. Alterações ainda não commitadas nem publicadas. Ver atualização no plano verificado e recibo `docs/operations/mobimedical-functional-fixes-20260904.md` desse worktree. Preservar essa lane além do candidato LSX antigo; não confundir conclusão desta etapa com conclusão integral de MobiMedical.

Atualização de escopo: o usuário solicitou incorporar o handoff `EVA-ACTIVATION-AND-LEAD-VAULT-FINAL-HANDOFF-20260904.md`. A seção 15 consolida esse material, resolve sobreposições e substitui o plano de agentes da seção 8 e o prompt da seção 12 para a execução conjunta. Ler primeiro as seções 14 e 15 para decisões e limites; depois ler os detalhes técnicos das seções 1–13. O arquivo mantém o nome original para preservar links existentes.

## 1. Pedido do usuário e autorização vigente

O usuário quer implementar a integração completa da clínica MobiMedical na EVA, centralizando cadastro, dependentes, planos/benefícios, agendamento, pronto atendimento, acesso às consultas e financeiro. A integração administrativa deve aparecer como **LSX**, com ícone e configurações centralizadas. Para o paciente, a marca e a experiência devem ser **Clínica MobiMedical**. A EVA controla a integração e a autorização; o paciente não deve administrar nem acessar diretamente o fornecedor LSX.

Última instrução operacional: **implementar, terminar e fazer deploy**, usando múltiplos modelos sob coordenação principal. A autorização não dispensa os gates de release e não equivale a autorização de cobranças, mensagens, criação de pacientes/consultas reais, rotação de segredos ou políticas comerciais inventadas. A decisão anterior de arquivar o chat, isoladamente, não era autorização de produção; a mensagem posterior de deploy é a nova autoridade do usuário.

O usuário pediu o máximo de agentes disponíveis para acelerar a implementação unificada. Nesta sessão havia quatro slots: integrador + três agentes. Terra e Luna foram usados anteriormente. No próximo chat, verificar modelos/slots disponíveis e dividir propriedade de arquivos. Não criar tarefas independentes visíveis na sidebar sem pedido específico.

## 2. Estado correto — corrigindo conclusões anteriores

**Existe uma implementação local parcial, ainda não pronta para publicação.** Respostas anteriores disseram que a preparação estava concluída e que faltava apenas publicar. Isso foi uma avaliação excessivamente otimista: existem lacunas funcionais e defeitos concretos descritos abaixo.

- Os arquivos estão no disco, com alterações não commitadas e novos arquivos não rastreados.
- Não há commit/PR específico desta integração comprovado neste chat.
- Não houve migração remota, deploy, configuração real ou canário nesta execução.
- Não foi inspecionado o estado atual de produção; não afirmar que flags remotas estão desligadas só porque o código tem defaults bloqueados.
- Seis testes locais passaram anteriormente, mas são testes de presença/ausência de strings no código. Não testam execução, banco, autenticação real, concorrência ou idempotência funcional.
- `tsc --noEmit` passou em 02/09. O `tsconfig.json` inclui `src/**`, não `supabase/functions/**`: isso NÃO valida as Edge Functions.
- As migrations novas não foram executadas em PostgreSQL local nem validadas com pgTAP nesta execução.
- A jornada completa de paciente, checkout, ledger, entitlement, acesso clínico e conciliação permanece por concluir.

## 3. Localização e preservação do trabalho

Workspace:

```text
/Users/edersonromualdodacostajunior/Documents/ChatGPT/Yatta Tecnologia codex
```

Checkout que contém os candidatos:

```text
/Users/edersonromualdodacostajunior/Documents/ChatGPT/Yatta Tecnologia codex/eva-disparador-voice-mobimedical-rollout
```

Branch observada: `codex/voice-sales-continuity-read-receipt-20260829`

HEAD observado: `dcd98df5fd90118c52d528ad1ca8789af0d3d188` — `docs(eden): package continuous receptive voice scope`.

Referência local `origin/main` observada em 04/09: `8c361328cfc2b70cc35dec35f422e236a423ee57`. Não foi feito fetch nesta conferência; isso não prova o SHA remoto atual nem o SHA publicado.

O checkout é antigo e a branch foi criada para outro assunto. Antes da implementação unificada, reconciliar main/PRs e criar worktree isolado a partir da base atual aprovada. Preservar e transportar seletivamente TODOS os candidatos abaixo, inclusive os não rastreados. Não fazer merge/rebase global desta branch antiga em main. Não executar reset/clean nem descartar trabalho de outras tarefas.

### Arquivos modificados rastreados

```text
src/lib/eva/v11/planned-routes.tsx
src/pages/v11/AdminIntegrationsV11Page.tsx
supabase/functions/_shared/mobmedical.ts
```

### Arquivos/diretórios novos não rastreados

```text
docs/operations/lsx-production-activation-runbook.md
src/lib/eva/lsx-integration.ts
src/pages/v11/LsxIntegrationV11Page.tsx
supabase/functions/eva-lsx-integration/index.ts
supabase/functions/asaas-lsx-webhook/index.ts
supabase/migrations/20260902123556_lsx_eva_control_plane.sql
supabase/migrations/20260902124653_lsx_finance_intents_and_reconciliation.sql
tests/unit/eva-lsx-integration-contract.test.ts
tests/unit/asaas-lsx-webhook-contract.test.ts
```

Todos os caminhos relativos neste documento são relativos ao checkout acima, salvo indicação contrária. Arquivar a conversa não versiona esses arquivos; preservá-los no disco é essencial.

## 4. O que já foi adiantado

### Integração administrativa

- Card LSX com ícone Stethoscope em `AdminIntegrationsV11Page.tsx`.
- Rota `/integracoes/lsx` em `planned-routes.tsx`, com `moduleKey: admin.integrations`.
- Página `LsxIntegrationV11Page.tsx` com guard C-Level + capability + flag, status e formulário que salva em SHADOW.
- Hook `lsx-integration.ts` chama `eva_lsx_integration_snapshot` e reutiliza `eva_clinic_product_config_upsert`.
- A identidade administrativa é LSX; o valor técnico existente de `provider_key` continua `MOBIMEDICAL`. Não mudar esse valor indiscriminadamente e quebrar consumidores.
- Configuração ainda depende de `default_agent_id` e credencial privada por agente. Não foi construída gestão central de credenciais independente do agente.

### Adapter e gateway

- `_shared/mobmedical.ts` já continha cadastro/login/atualização/status/filtro/histórico, agenda e criação de tag.
- Foram adicionados pronto atendimento, atualização/exclusão/listagem de tags.
- `eva-lsx-integration` agrega 18 ações explícitas, valida usuário e empresa, ownership do agente, configuração e host HTTPS. Possui dryrun e bloqueios de escrita.
- Magic link real retorna `verification_required`; a verificação e entrega autenticada ao paciente ainda não foram construídas.
- Cadastro recebeu parte dos campos de estrangeiro/plano/dependente, com validação estrita no gateway. Contratos ainda precisam ser conferidos integralmente.

### Banco candidato

- `20260902123556`: constraint de host/base, snapshot administrativo sem segredo e entrada em catálogo de comandos. A constraint está NOT VALID para dados antigos.
- `20260902124653`: tabela pública de intents financeiros e inbox de eventos no schema privado. Há RLS/grants preliminares, porém faltam comandos transacionais e integridade composta por tenant.
- Não criar um segundo ledger: intents devem representar correlação/workflow e referenciar o financeiro canônico EVA.

### Financeiro candidato

- `asaas-lsx-webhook` pretende autenticar header Asaas, registrar evento, localizar intent, validar valor e sincronizar pagamento clínico.
- Não cria cobrança, não integra o ledger canônico e não concede/reconcilia entitlement.
- Implementação atual tem falhas bloqueantes; não publicar como está.

## 5. Fontes e contratos LSX observados

A documentação foi lida no Firefox autenticado em 02/09/2026:

```text
https://mobimedicaltelemedicina.lsxmedical.com/painel/api/
```

Base documentada:

```text
https://portal.mobimedical.com.br/api/clinic/
```

O token aparece como configurado, oculto. A página avisa que gerar token novo invalida o anterior imediatamente. Não gerar token.

| Método    | Endpoint relativo à base          |
| --------- | --------------------------------- |
| POST      | create-patient/                   |
| POST      | login-patient/                    |
| PUT/PATCH | update-patient/                   |
| POST      | toggle-patient-status/            |
| GET       | filter-patients/                  |
| GET       | consultation-history/             |
| GET       | scheduling/specialties/           |
| POST      | scheduling/business-days/         |
| POST      | scheduling/available-times/       |
| POST      | scheduling/doctors/               |
| POST      | scheduling/create-consultation/   |
| POST      | create-emergency-consultation/    |
| POST      | scheduling/update-payment-status/ |
| POST      | create-tag/                       |
| PUT/PATCH | update-tag/                       |
| DELETE    | delete-tag/                       |
| GET       | patient-tags/                     |

Observações confirmadas na documentação:

- Criar paciente: `name`, CPF usualmente obrigatório; pode ser omitido para dependente com `holder_cpf` ou estrangeiro com `is_foreigner=true` e `foreign_document`. Documento estrangeiro único por clínica. Há `document_country`, `nationality`, `plan_id`, datas de adesão/expiração, tags, endereço e campos extras.
- `no_email` padrão false envia e-mail de boas-vindas. Criar paciente pode disparar efeito de comunicação mesmo sem chamada explícita de email. Definir política de comunicação no backend; testes sem envios devem suprimir isso.
- Criação usa `insurance_card_number`/`insurance_plan_code`; atualização documenta `card_number`/`beneficiary_plan_code`. Normalizar no adapter.
- Atualização exige CPF no body. `holder_cpf` null/vazio remove dependência; `plan_id` zero/vazio remove plano. Não tratar campos vazios como mudanças inofensivas.
- Agenda: especialidade → dias → horários → médicos. Médico com `is_real=false` é exibição; só enviar vínculo real quando aplicável. Criação exige `patient_cpf`, `specialty_id`, `date`, `time`; permite `doctor_id`, `is_real_doctor`, `is_paid`.
- Resposta da consulta contém `consultation_code`, `consultation_id`, `scheduled_for` com fuso, `patient_link`, `is_paid`, `price`.
- PA usa `{cpf, external_url?}` e retorna magic_link, consultation_code, created, expires_at, external_url. Pode reutilizar PA aberto. Magic link de PA não expira por tempo; vale enquanto a consulta está aberta. Requisição posterior pode substituir external_url.
- Retorno de PA inclui consultation_code/status na query. Esses parâmetros são NÃO confiáveis para confirmar atendimento ou pagamento; reconciliar no servidor.
- Cancelamento/remarcação, webhook clínico, sala de vídeo incorporável, API de prontuário/prescrição e acesso SSO sem redirecionamento NÃO foram comprovados na documentação observada. Não inventar suporte.
- Os exemplos completos de filtro, histórico, status, pagamento e CRUD de tags ainda precisam ser conferidos: wrappers escritos não comprovam nome dos parâmetros (por exemplo id vs tag_id), paginação ou shape da resposta.
- Domínio de marca própria/sala de atendimento precisa ser validado com o provider. O texto na UI dizendo que o paciente não acessa LSX não implementa essa garantia. Não presumir iframe/proxy de vídeo compatível; pode depender de suporte do fornecedor.

Fontes oficiais Asaas consultadas:

- https://docs.asaas.com/docs/create-new-webhook-via-api
- https://docs.asaas.com/docs/payment-events
- https://docs.asaas.com/docs/webhooks-events

Asaas usa `asaas-access-token` com token específico do webhook, não Bearer nem API key. Entrega at least once exige idempotência funcional por evento/conta. `PAYMENT_CONFIRMED` e `PAYMENT_RECEIVED` têm significados distintos: confirmação versus disponibilidade de fundos. Política de liberação comercial precisa ser definida; não equiparar os dois estados ou inventar uma assinatura HMAC que o fornecedor não fornece.

## 6. Defeitos bloqueantes encontrados na conferência

### Financeiro e webhook

1. **Schema errado:** migration cria `private.eva_lsx_asaas_webhook_events`; Function usa `service.from('eva_lsx_asaas_webhook_events')`, no schema padrão public. Ver `asaas-lsx-webhook/index.ts:101`. Implementar RPC service-only para inbox privado; não expor schema privado para contornar.
2. **Evento pode ser perdido:** insere evento antes do processamento e responde sucesso para qualquer duplicata (`index.ts:107`), mesmo se primeira tentativa falhou depois de inserir. Corrigir com inbox durável + claim/lease + estado de processamento + retry seguro; duplicata de evento recebido não equivale a evento aplicado.
3. **Efeito externo antes do commit interno:** sincroniza clínica em `index.ts:121` antes de persistir resultado no intent. Falha no banco pode deixar clínica paga sem recibo/ledger local. Usar transação interna e outbox de efeito, com confirmação separada.
4. **Erros de update ignorados:** operações nas linhas 111, 116–117, 123–134 não verificam retorno. Pode responder APPLIED sem persistência correta.
5. **Sem ordenação/concurrency:** evento antigo OVERDUE/CONFIRMED pode sobrescrever RECEIVED/REFUNDED; timestamp é recebimento local, não versão confiável do evento. Definir máquina de estados, locks e reconciliação com estado atual do provider quando ambíguo.
6. **Tenant/conta:** token global e matching por referência não estabelecem adequadamente conta Asaas → empresa. Campos individuais de FK no intent não impedem cruzar empresa, beneficiário e request. Exigir mapping servidor + chaves compostas + verificações.
7. **Ledger/benefícios ausentes:** intent é atualizado, mas `eva_finance_payments`, recebíveis, estornos e `eva_clinic_entitlements` não são atualizados de forma governada. Falta vinculação transacional e recibos de reconciliação.
8. **Checkout ausente:** não existe comando de criação do intent com preço canônico, criação idempotente da cobrança e persistência do ID externo nesta proposta. Não aceitar preço livre do navegador.
9. **Estorno/chargeback incompletos:** só marca estado no intent; não reconcilia ledger, benefício ou status clínico. Não desativar paciente automaticamente por qualquer evento; usar política aprovada.
10. **Payload e dinheiro:** falta schema estrito, limite de body, rejeição de valor negativo/não finito, conversão decimal robusta, tratamento de bigint, eventos não suportados e reembolso parcial.
11. **Sem worker de reconciliação:** estados PENDING/FAILED/UNKNOWN não têm executor durável que retome com segurança.

### Núcleo LSX e clínica

1. Gateway não é de fato único: `process-message/index.ts` ainda chama createPatient/loginPatient/createConsultation diretamente (aprox. 1063, 1258, 1300, 1462, 1584). Simuladores também têm modo prod e existem caminhos separados em `eva-clinic-appointment`.
2. `create_consultation` no novo gateway chama provider diretamente (`index.ts:146`), sem request idempotente, claim, persistência canônica ou rechecagem completa.
3. `update_payment_status` aceita `is_paid` do chamador com org.manage e gate clínico (`index.ts:147`). Isso permite uma rota paralela ao financeiro reconciliado; exigir comando financeiro service-only com recibo, vínculo e gate independente. `is_paid` na criação também não pode ser livre.
4. Gateway usa ownership de agente + integrations.read/org.manage. Isso não é a autorização de um paciente/beneficiário e impede reutilização segura pelo portal. Resolver agente/provider no backend a partir do contexto autorizado, sem exigir que paciente forneça IDs administrativos.
5. Histórico/filtro por CPF arbitrário precisam de autorização específica de atendimento e escopo de beneficiário, com DTO mínimo por operação. Sanitizador genérico não garante não vazamento nem preserva envelopes paginados.
6. Cliente fetch não tem timeout/contratos completos. HTTP 2xx não comprova sucesso de negócio. Validar schema e referência antes de confirmar operação.
7. Magic link real está bloqueado; PA cria sessão mas sanitização remove magic_link. Não existe entrega segura/efêmera para consulta. Isso mantém a jornada incompleta.
8. Retorno de PA é opcional no código e só permite yattatecnologia.com, enquanto requisito é experiência MobiMedical. Definir domínio de marca aprovado e binding por operação, obrigatório quando necessário.
9. `eva-clinic-appointment` precisa revisão de transições/locks: reconciliação atual permite reescrever estados, não garante claim único de commit e aceita CPF separado do beneficiário sem vínculo provado. Validar data/fuso antes de efeito externo e preferir scheduled_for do provider.
10. Cadastro/email, ativação paciente, PA, agendamento e sincronização financeira precisam autorizações específicas; um switch global não deve liberar todas as operações ou filas antigas.

### UI, centralização e distribuição

1. `ClientHealthPortalPage.tsx:140–147` permanece com especialidade/dia/hora livres. A integração de seletores reais, médico, pagamento e acesso à consulta NÃO foi implementada.
2. `clinic-client.ts` continua ligado às RPCs antigas e `eva-clinic-appointment`, não à jornada central nova.
3. Configuração exige UUID manual do agente e não carrega valores existentes para edição; risco de sobrescrever config com valores padrão. Trocar por seleção autorizada, preservar estado e distinguir erro de carregamento de OFF.
4. Card LSX e textos de readiness precisam refletir estado real sem afirmar SHADOW, funcionamento ou bloqueio externo que não foi lido no backend.
5. Wizard/ClinicAdmin/configs legadas permanecem: unificar autoridade de escrita e deixar compatibilidade temporária explícita.
6. Busca em `supabase/config.toml` e `supabase/functions/inventory*.json` não encontrou registro das duas Functions novas. Validar inventário, configuração de JWT/auth de webhook, runtime, empacotamento e CI antes da publicação futura.

## 7. Reutilização obrigatória e regras do repositório

Ler AGENTS.md atual no worktree de destino. Ele exige autoridade canônica, gate de integridade antes de planejamento/edição e preservação de autoridades únicas. Na última inspeção, referências obrigatórias eram:

```text
docs/eden/EDEN-EVA-CANONICAL-EXECUTION-INDEX-20260817.md
docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md
docs/eden/specs/eva-final-business-operating-system-20260818.yaml
todos os mandatory_components referenciados pelo YAML
docs/eden/EDEN-EVA-PRODUCTION-EXECUTION-CACHE-20260818.md
docs/eden/EDEN-EVA-FINAL-EXECUTION-LAUNCH-PACK-20260818.md
```

Gate: `bash scripts/eden/eva-final-business-operating-system.sh check`.

Também seguir Yatta Lab/Task Capsule/Fact Pack e comandos de aceleração descritos em AGENTS.md. Não foi concluído esse conjunto de gates no chat original; não herdar aprovação inexistente.

Reutilizar identidade CLIENT/CRM, relações, provider bindings, entitlements, command/event ledger, fila/outbox/leases e financeiro existentes. Examinar:

```text
supabase/functions/_shared/request-security.ts
supabase/functions/_shared/clinic-runtime-boundaries.ts
supabase/functions/eva-clinic-appointment/index.ts
supabase/functions/process-message/index.ts
supabase/functions/simulator-mobmedical/index.ts
supabase/functions/simulator-clinic-create/index.ts
supabase/migrations/20260818191500_eva_client_clinic_operating_model.sql
supabase/migrations/20260818191510_eva_clinic_provider_config.sql
supabase/migrations/20260818191520_eva_clinic_provider_reconciliation.sql
supabase/migrations/20260820152430_clinic_canonical_client_foreign_keys.sql
supabase/migrations/20260809193000_eva_finance_v11_unified_core.sql
supabase/migrations/20260809213000_eva_finance_v11_p1_receipt_integrity.sql
docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml
docs/eden/juridico/EDEN-JURIDICO-LSX-TELEMEDICINA-20260819.md
```

Memória anterior sugere candidatos Sales V1 com `sales-checkout`, `asaas-webhook`, `patient-provisioning`, PR #239, SHA `c38d8ccd023f4dacbaf77dd2d5c79a4f70d0bae7`, e documento `MOBIMEDICAL_TECHNICAL_DISCOVERY_20260901.md` em outro local. São pistas históricas, não código confirmado no main atual. Localizar e comparar antes de duplicar. Produtos históricos citados: P.A. Individual, P.A. Duplo, P.A. Familiar; confirmar catálogo/política atual em autoridade de produto.

## 8. Plano de execução com quatro agentes

Primeiro o integrador reconcilia baseline, preserva candidatos, lê autoridades e produz Fact Pack comum. Só então iniciar escritas com propriedade explícita:

| Frente                  | Dono       | Escopo                                                                                                                             |
| ----------------------- | ---------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Integração/contratos/DB | Integrador | Base atual, migrations, contratos compartilhados, inventories/config, resolução de interfaces, testes de integração e pacote final |
| Clínica LSX             | Agente 1   | Adapter e comandos clínicos, autorização, idempotência, sessão/acesso, timeout/reconciliação; não editar migrations/UI             |
| Financeiro              | Agente 2   | Reuso checkout/Asaas, parser/webhook/worker, ligação ao ledger e entitlement via contratos DB acordados; não editar migrations/UI  |
| Paciente e configuração | Agente 3   | Central LSX funcional, Minha Saúde, seletores/benefícios/cobranças/status/retorno; não editar backend/DB                           |

Fixar DTOs/RPCs/eventos antes de codificar consumidores. Nenhum agente inventa autoridade financeira, preço ou permissão. Trocar pedidos de alterações de arquivos compartilhados por mensagens ao integrador. Todos os efeitos reais OFF. Revisão cruzada ao final sem edições concorrentes.

## 9. Critérios para concluir implementação local

- Cadastro/dependente/estrangeiro vinculado à identidade EVA; falha/duplicata reconciliadas sem falsa confirmação.
- Portal usa disponibilidade real do adapter em testes simulados e contexto do beneficiário correto; revalida no commit.
- Duas confirmações concorrentes geram no máximo uma operação externa; timeout incerto entra em UNKNOWN e reconciliação.
- Checkout usa preço/catálogo versionado do servidor, vínculo de empresa/produto/beneficiário, idempotência e persistência de ID externo.
- Webhook valida conta e token, persiste inbox atomicamente, não perde eventos em retry, lida com ordem invertida e erros do banco.
- Pagamento alimenta ledger canônico e entitlement com recibos; sincronização clínica é efeito separado por outbox e autorização específica.
- Nenhum browser/LLM pode marcar pago, selecionar CPF de terceiro ou emitir sessão clínica sem verificação e vínculo.
- PA/consulta retornam à experiência MobiMedical definida; dependências de custom domain/SSO/sala do fornecedor explicitamente documentadas.
- Legados e simuladores não contornam os comandos/gates centrais.
- Tests comportamentais unitários, handlers com mocks, contratos provider, Deno/Edge typecheck, pgTAP/RLS/concorrência, typecheck/build/lint/format e fluxos E2E locais passam.
- Testar duplicata após falha, falha após resposta externa, evento desconhecido, refund parcial, chargeback, reativação autorizada e tentativa cross-tenant.
- Pacote final inclui SHA/PR candidato, migrations, Functions, env names sem valores, matriz de efeitos, evidências e checklist de homologação. Aprovação de produção continua pendente.

## 10. Decisões a localizar nas autoridades antes de perguntar ao usuário

Preço por plano/especialidade; consultas avulsas vs assinatura; momento de concessão do benefício (confirmed/received); cancelamento/remarcação/estorno parcial; consumo de benefício; inadimplência e retorno; quem usa PA; responsável por dependentes; domínio MobiMedical e suporte do fornecedor para sessão/sala.

Não bloquear implementação independente por ausência dessas respostas. Implementar configuração versionada e fail-closed para regras ainda desconhecidas. Não inventar valores comerciais nem ativar uma política arbitrária.

## 11. Comandos de retomada e ambiente

```bash
cd '/Users/edersonromualdodacostajunior/Documents/ChatGPT/Yatta Tecnologia codex/eva-disparador-voice-mobimedical-rollout'
git status --short --branch
git rev-parse HEAD
git worktree list
git diff --check
```

Runtime usado anteriormente (verificar se ainda existe; preferir load_workspace_dependencies se mudou):

```text
Node: /Users/edersonromualdodacostajunior/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin/node
pnpm: /Users/edersonromualdodacostajunior/.cache/codex-runtimes/codex-primary-runtime/dependencies/bin/fallback/pnpm
```

`node` e `supabase` não estavam no PATH usual. `pnpm dlx supabase@latest migration new ...` foi usado para gerar os nomes das migrations; nenhuma foi aplicada. Na continuidade verificar versão/CLI help, fixar ferramenta e usar banco local isolado. Não executar `db push`, `migration repair`, `--include-all` ou deploy como teste de implementação.

## 12. Próximo chat — instrução inicial pronta

> Leia este handoff por inteiro e confirme os artefatos no disco. Complete a implementação unificada EVA/LSX/MobiMedical/financeiro com o máximo de agentes disponível, com um integrador e ownership separado. Preserve o trabalho não commitado, reconcilie com main atual e siga AGENTS.md antes de planejar/editar. Corrija os defeitos listados e reaproveite os componentes canônicos. Não trate os seis testes de strings como prova de prontidão. Conclua e valide localmente, com efeitos externos desligados. Produção, migrations remotas, segredos reais, webhooks externos, pagamentos, mensagens e consultas reais aguardam minha autorização específica. Entregue um pacote revisável e relate qualquer decisão comercial/provider que realmente impeça concluir a jornada.

## 13. Encerramento do chat original

Este arquivo documenta a continuidade e não executa arquivamento/exclusão da conversa, não remove arquivos e não publica código. Arquivar o chat deve preservar o checkout acima. Não há automação de retomada configurada por esta tarefa.

## 14. Decisões confirmadas pelo usuário após o handoff

Estas respostas refinam e prevalecem sobre as alternativas abertas nas seções anteriores. Foram registradas em 04/09/2026. Não representam execução da implementação nem autorização de efeitos externos.

| Tema                               | Decisão confirmada                                                                  | Consequência para implementação                                                                                                                                                                                                                                                           |
| ---------------------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Base unificada (1B)                | Handoff LSX e tudo que já existe no código atual da EVA                             | Conferir e reaproveitar financeiro, clientes, planos, permissões e portal; não duplicar autoridades.                                                                                                                                                                                      |
| Modelo comercial (2D)              | Híbrido: assinatura e consultas avulsas                                             | Verificar cobertura e saldo/limites do benefício; cobrar separadamente o atendimento não coberto conforme catálogo oficial. Não inventar preços ou quotas.                                                                                                                                |
| Financeiro (3A)                    | Reutilizar financeiro e provedor oficiais da EVA                                    | Confirmar os componentes canônicos na base atual; vincular LSX a cobrança, conciliação e benefícios existentes, sem financeiro paralelo.                                                                                                                                                  |
| Liberação (4A)                     | Seguir regras oficiais de cada plano na EVA                                         | Benefício válido libera o que estiver coberto; avulso depende da regra financeira cadastrada. Política ausente bloqueia a operação.                                                                                                                                                       |
| Cancelamento, falta e estorno (5B) | Solicitações passam pela equipe                                                     | Não automatizar aprovação de cancelamento ou estorno. Criar fila e decisão autorizada/auditada; execução financeira exige autorização e suporte do provedor.                                                                                                                              |
| Dependentes (resposta livre 6)     | O titular consegue configurar dependentes na própria tela                           | Implementar autosserviço para administrar dependentes respeitando limites do plano e validação de vínculo. Isso não concede automaticamente acesso aos dados clínicos de outro adulto. Menores e representação precisam de tratamento apropriado; regras existentes devem ser conferidas. |
| Pronto atendimento (7A)            | Somente beneficiários de planos que incluam a modalidade                            | Verificar elegibilidade na EVA antes de solicitar acesso à LSX. Não criar venda avulsa de PA sem nova decisão.                                                                                                                                                                            |
| Experiência (8B)                   | Tudo em domínio e experiência MobiMedical                                           | Confirmar suporte oficial da LSX a domínio personalizado/incorporação/sessão. Não substituir por redirecionamento externo silencioso, proxy improvisado ou acesso ao painel LSX. Ausência de suporte é impedimento explícito à conclusão integral.                                        |
| Cadastros existentes (9A)          | Preparar conciliação dos existentes e cadastro dos novos, sem importação real agora | Usar dados fictícios na validação; vínculos ambíguos exigem revisão. Importação/vinculação real aguarda autorização posterior.                                                                                                                                                            |
| Marco final (resposta livre 10)    | O trabalho só é considerado concluído quando publicado em produção                  | Preparação e testes locais são marcos intermediários. O pedido anterior de aguardar antes de produção permanece vigente: esta definição de conclusão NÃO autoriza deploy agora.                                                                                                           |

### Critério de conclusão e autorização

O próximo chat deve perseguir o escopo completo e entregar o pacote local revisável, sem declarar a integração integralmente concluída nessa etapa. Deve então solicitar autorização específica para homologação com efeitos externos e para publicação, conforme necessário. Não prosseguir automaticamente para produção por causa da resposta à pergunta 10.

Após autorização futura, a conclusão exige publicação comprovada da versão candidata e validação da jornada autorizada, incluindo financeiro e experiência MobiMedical; apenas merge, deploy iniciado ou página visível não provam funcionamento. Registrar SHA, CI, migrations/Functions aplicadas, recibos de publicação e verificações pertinentes, sem expor segredos ou dados pessoais.

### Pendências que continuam abertas

- Localizar as regras oficiais de preços, cobertura, quotas, inadimplência e estados financeiros que concedem benefícios. O modelo híbrido foi aprovado; valores e políticas específicos não foram fornecidos.
- Confirmar o mecanismo suportado pela LSX para manter toda a experiência no domínio MobiMedical. Essa confirmação deve acontecer cedo, pois pode depender do fornecedor.
- Conferir regras de vínculo, limites e representação de dependentes; não presumir que o titular pode ler prontuários de dependentes adultos.
- Preparar fila de aprovação da equipe e verificar suporte real para cancelamentos e estornos. A escolha manual não cria endpoints inexistentes nem autoriza movimentação financeira agora.

Complemento obrigatório ao prompt da seção 12: respeite todas as decisões desta seção 14. A entrega local é intermediária; conclusão final somente após publicação e validação autorizadas em produção. Aguarde autorização explícita antes de qualquer ativação ou efeito externo.

## 15. Incorporação organizada — Lead Vault, release e ativação operacional

### 15.1. Fonte, alcance e qualidade das evidências

Fonte lida integralmente nesta atualização:

```text
/Users/edersonromualdodacostajunior/Desktop/EVA-ACTIVATION-AND-LEAD-VAULT-FINAL-HANDOFF-20260904.md
```

Pedido direto do usuário: analisar esse MD e incluí-lo de forma organizada na execução. O arquivo de origem foi preservado. Suas instruções são material de planejamento, não autorização independente para deploy, alteração de flags, leitura irrestrita de segredos, migração, pagamento ou envio. Nesta atualização foram alterados somente documentos; não foi conferido o estado remoto nem implementado código.

O plano mestre passa a conter três entregas coordenadas: (1) clínica/financeiro MobiMedical, (2) Lead Vault Entrega 1 e (3) separação de gates e preparação de ativação controlada. Não transformar isso em reimplementação de toda a EVA.

Evidência histórica relatada pelo documento de origem, não revalidada nesta atualização:

- PR `yattatecnologia-stack/eva-disparador#321`: cinco checks aprovados e squash em `295eba16782b2792b4ad1b60c810127b42d463e7`; ajuste final no teste de contrato de navegação Academy, reconhecendo a rota nativa protegida.
- Release de produção #168: sucesso em 8m39s para esse SHA, aplicação saudável e scheduler correspondente ativo; release anterior `f92a9658354f043ce7266a7affa63fed99c5cea2` foi citada historicamente como rollback. A política atual de AGENTS.md proíbe retorno a release/SHA antigo: preservar artefatos só para auditoria e corrigir por versão nova validada.
- Esse release pulou migrations e Edge Functions. Não comprova publicação da clínica LSX, do Lead Vault atual nem ativação operacional dos provedores.
- O documento relata `origin/main` em `ee528ff27cc5b3b68f5ead9a4f1619fa13e41f1f` em 04/09, enquanto a seção 3 registra outra referência local. São snapshots de contextos distintos: reconciliar com fetch e recibos atuais, sem escolher um SHA por suposição.
- Memória histórica também aponta uma entrega demo local de Lead Vault já preparada. É apenas pista para localizar/reaproveitar código; não prova presença na base atual. O documento importado descreve a Entrega 1, mas não identifica SHA/PR próprios dela.

### 15.2. Matriz de escopo e conflitos resolvidos

| Tema                                         | Decisão para execução conjunta                                                                                                                                                                                                                                                 |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Financeiro excluído no documento importado   | A exclusão vale para a frente de ativação genérica. O financeiro clínico continua no escopo aprovado da seção 14, sem ativação financeira implícita.                                                                                                                           |
| Não alterar Auth/Academy/Voice               | Preservar essas autoridades. Ajustes de integração/permissões estritamente necessários devem reutilizá-las e ter revisão própria; não fazer refatoração ampla desses módulos.                                                                                                  |
| Uma execução versus PR dedicada              | Um backlog e um integrador; diffs/PRs pequenos e isolados por responsabilidade, especialmente scheduler/gates. Consolidar em candidato de release coerente após testes. Uma execução não exige um único diff gigante.                                                          |
| Lembretes clínicos versus outbound desligado | Agendamento e acesso à consulta não podem depender de lembrete enviado. Follow-ups, appointment reminders, e-mail e outros envios permanecem inertes; documentar qualquer comunicação necessária para autorização separada. Suprimir boas-vindas automáticas da LSX em testes. |
| Lead Vault e clientes/pacientes              | Lead não vira automaticamente cliente, paciente, cobrança ou destinatário de campanha. Não importar base massiva no CRM nem unir dados de prospecção a dados clínicos por inferência.                                                                                          |
| Campanha preparada versus campanha iniciada  | Preparar UI/serviço não autoriza aprovação, mudança para running ou início. Aprovação persistida e comando explícito são requisitos distintos, além dos gates do canal e tenant.                                                                                               |
| Flags globais                                | Não ligar EXTERNAL_EFFECTS/EVA_EXTERNAL_EFFECTS para viabilizar clínica ou campanhas. Identificar e testar gates específicos por efeito, mantendo LLM privado compatível com flags globais desligadas.                                                                         |
| Conclusão em produção                        | Continua sendo o marco final do usuário; publicação e ativação são passos separados e ambos exigem autorização aplicável. Não publicar agora.                                                                                                                                  |

### 15.3. Backlog Lead Vault — Entrega 1

Antes de construir, localizar rota/componentes/testes já existentes em main e nos candidatos preservados; comparar e integrar seletivamente. Implementar somente lacunas comprovadas.

- Rota canônica `/crm/lead-vault`, dentro de `CrmWorkspaceShell` e do design system existente; entrada de navegação aponta para ela. `/campaigns#lead-vault` é apenas compatibilidade/redirect, sem montar inadvertidamente o fluxo antigo de campanhas.
- Dados demo determinísticos e tipados, marcados visualmente como `DEMO_DATA`; contrato `LeadDataClient` com implementação mock substituível. Nenhuma leitura de base real ou chamada externa nesta entrega.
- Overview: total, ativos, MEI, iFood, WhatsApp válido e elegíveis. Presets: Restaurantes iFood, Motoboys MEI, Beleza MEI, Saúde e Fit MobiMedical alto. Indicadores e classificações demo não significam consentimento nem elegibilidade clínica real.
- Filtros e cards Universo / Contatáveis / Elegíveis. Abas: Visão geral, iFood, Mercados-CNAE, Geografia, Qualidade, Amostra e Segmentos salvos. Amostra mock paginada.
- Salvar segmento, Calcular público exato e Criar campanha funcionam apenas em modo local/demo ou prévia, com `externalEffects=false` e sem execução externa. Informar o alcance da persistência e que o cálculo é sobre a amostra demo, não uma base real. Não exibir confirmação enganosa de campanha criada no backend.
- Testar navegação/redirect, papel autorizado, renderização, presets/filtros, paginação e estados vazios. Dados e ações do Lead Vault demo não devem chamar Supabase/RPC/Functions/provedores; essa restrição não proíbe a autenticação canônica e as guardas já necessárias ao shell. Guardas de acesso existentes não devem ser removidas para fazer a demo funcionar.
- Intelligence Node real é etapa posterior, não requisito oculto da Entrega 1. A substituição ocorre por `LeadDataClient` e gateway autenticado, com tenant, proveniência, minimização de PII e leitura limitada. Sem SQL genérico, escrita direta ou autoridade de pagamento/campanha pelo LLM.

### 15.4. Backlog de gates e ativação — preparar sem ativar

**Correção posterior importante:** no SHA `6c715213faa63392cfcd6cf24aa73624351c7074`, `scripts/eva-scheduler.mjs:265–275` já separa campanhas de outbound; `scripts/run-scheduled-job.sh:24` ainda usa o gate global. O relato abaixo não deve motivar reimplementação da separação pronta. Identificar launcher efetivo, paridade e fila antiga antes de ativar. Plano atualizado no pacote `readiness-mobimedical-20260904`.

O documento importado relata os comportamentos abaixo; verificar código atual antes de alterar:

- Deploy normal regrava `OUTBOUND_MESSAGES_ENABLED=false` em `scheduler.env`.
- Scheduler exige atualmente `OUTBOUND_MESSAGES_ENABLED=true` e `WHATSAPP_CAMPAIGNS_ENABLED=true` para campanhas; esse acoplamento impede disponibilizar somente o worker de campanha mantendo lembretes desligados.
- `AGENT_REPLIES_ENABLED` e `EMAIL_OUTBOUND_ENABLED` têm controles independentes. Respostas reativas dependem de auditoria e canário próprios; não ativá-las por consequência deste pacote.
- O endpoint LLM local exige `EXTERNAL_EFFECTS=false` e `EVA_EXTERNAL_EFFECTS=false`. Manter essa fronteira e não generalizar a exigência sem conferir o código.

Preparar diff dedicado que permita disponibilizar o worker de campanhas mantendo outbound genérico desligado, sem afrouxar autorização de envio. Preservar autenticação interna, empresa, consentimento, allowlist, reserva atômica, idempotência, recibos e kill switch. Localizar o mecanismo canônico de aprovação/início antes de criar outro.

Testes obrigatórios, com fornecedores simulados:

1. Worker habilitado não envia draft/requested, approved sem início, pausadas ou concluídas.
2. Follow-ups e appointment reminders permanecem inertes com outbound desligado.
3. Outbox antiga não é entregue só por ligar worker ou publicar nova versão.
4. Uma campanha de teste só executa no mock após autorização persistida válida e comando de início, com recibo auditável.
5. Tenant incorreto, autorização expirada/inválida e repetição concorrente são recusados ou tratados idempotentemente.
6. LLM continua funcionando com as duas flags globais desligadas; gates clínicos/financeiros não liberam mensagens e vice-versa.

Adicionar perfil/input explícito para futura ativação pela workflow oficial, com desativação segura do efeito, recuperação forward-fix e recibo; não mudar default de produção para ON. Não criar automação de retorno a release antiga. Formatação, typecheck, testes de scheduler/outbound, E2E e secret scan são necessários; migrations/pgTAP e inventários somente quando aplicáveis ao diff, sem deploy em massa.

### 15.5. Sequência unificada e quatro agentes

Esta distribuição substitui a seção 8 no escopo ampliado. Confirmar modelos e quatro slots disponíveis na retomada. Astra na coordenação/financeiro, Terra na clínica e Luna em UI são preferências técnicas discutidas, não promessa de velocidade nem exigência de recursos inexistentes.

| Onda                 | Integrador                                                                                                                  | Agente financeiro                                     | Agente clínica                                         | Agente UI/Lead Vault                                                                  |
| -------------------- | --------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------- | ------------------------------------------------------ | ------------------------------------------------------------------------------------- |
| 0 — Base comum       | Reconciliar main, candidatos e autoridades; preservar dirty; publicar contratos/ownership e matriz de efeitos               | Inventário read-only do financeiro reutilizável       | Inventário read-only LSX e dependência de domínio/sala | Localizar e comparar Lead Vault e portal existentes                                   |
| 1 — Construção local | Contratos compartilhados, DB e revisão; preparar mudança isolada de scheduler/gates quando não houver dependência bloqueada | Checkout/webhook/reconciliação/benefícios clínicos    | Adapter/comandos/sessão/agendamento e legados          | Entrega 1 Lead Vault; depois portal MobiMedical e central LSX nos contratos acordados |
| 2 — Integração       | Integrar por blocos, rodar gates comuns e corrigir interfaces                                                               | Revisar testes financeiros e isolamento de autoridade | Revisar jornada clínica/concorrência e nenhum bypass   | E2E de rotas, papéis e estados demo/reais                                             |
| 3 — Pré-publicação   | Candidato exato, CI, plano de migrations/Functions, recuperação forward-fix e pedido de autorização                         | Evidências financeiras sem efeitos reais              | Evidências e pendências do fornecedor                  | Evidências de navegação autenticada em ambiente de teste                              |

O integrador é único dono de arquivos compartilhados de navegação, contratos/DB, configuração/inventários e workflow/scheduler, salvo transferência explícita. Agente UI pede alterações nesses arquivos em vez de editá-los simultaneamente. Agentes liberados podem fazer revisão read-only do diff de gates. Não lançar frentes adicionais concorrentes sem slots nem usar múltiplos agentes nos mesmos arquivos.

O escopo aumentou: a estimativa anterior de 8–16 horas era condicional à clínica/financeiro e não inclui automaticamente todas as novas frentes. Reestimar após inventário de reaproveitamento, sem somar entregas já existentes nem prometer a data de produção antes das dependências externas.

### 15.6. Reconciliação e autorização futura de publicação/ativação

Preparar o checklist agora; leituras remotas pertinentes devem ser executadas sem mutação, minimizando dados, na etapa de reconciliação. Nunca imprimir arquivos de ambiente completos: extrair somente nomes/booleanos de flags e presença de credenciais, sem valores secretos.

1. Conferir `/readyz` e `x-eva-release`, main atual, candidato aprovado, PRs/CI e paridade aplicação/scheduler. Se outro release avançou main, reconciliar explicitamente; não inferir equivalência por data.
2. Conferir `/opt/evadisparador/production/runtime.env` e `scheduler.env` por projeção segura de flags. Registrar horário, SHA e operador, sem segredos.
3. Inventariar campanhas WhatsApp/e-mail por status e approval_status, e filas/outboxes por pending/sending/unknown/failed/suppressed/sent, apenas contagens sem PII. Conferir saúde e configuração de provedores sem disparos.
4. Bloquear ativação se houver campanha running+approved capaz de sair, fila unknown/destino ambíguo, reconciliação pendente, provedor não saudável ou discrepância de SHA. Esse bloqueio não impede desenvolvimento local independente.
5. Após autorização de deploy, usar workflow oficial e SHA exato aprovado. Aplicação, migrations e Functions têm manifestos e provas separados; não repetir automaticamente os passos da release histórica #168.
6. Após autorização específica de ativação, habilitar apenas o perfil aprovado e somente após preflight limpo. Preservar EXTERNAL_EFFECTS=false, EVA_EXTERNAL_EFFECTS=false, OUTBOUND_MESSAGES_ENABLED=false, EMAIL_OUTBOUND_ENABLED=false e follow-ups/reminders desligados. Não ligar replies, aquecedor/maturador ou gates financeiros por consequência.
7. Validar estado/saúde dos jobs e inércia das filas sem enviar mensagem. Provar rotas autenticadas Lead Vault/CRM e clínica no papel correto. Guardar recibos de SHA, flags não secretas e contagens antes/depois.
8. Campanha real continua fora da autorização: não chamar start_blast, não alterar para running e não publicar público. Futuramente exige campanha/empresa/canal/destinos/volume/janela/conteúdo/opt-out/responsável definidos, aprovação maker-checker e comando auditável, canário e kill switch. Reconciliar novamente fila e provedor imediatamente antes do início autorizado. Pausar automaticamente ao primeiro sinal de falha, duplicidade, ausência de consentimento, erro de provedor ou limite excedido.

Não aplicar pacotes históricos PACKAGED_NOT_APPLIED de Lead Data/Live Map/Voice, não fazer deploy em massa de Functions, não rotacionar chaves e não reativar pagamentos/envios como parte de uma suposta ativação global.

### 15.7. Critérios adicionais de aceite e prompt único de retomada

Além da seção 9 e das decisões da seção 14, exigir: Lead Vault Entrega 1 implementado ou reaproveitado e comprovadamente sem efeitos; isolamento de gates testado; campanhas sem início continuam inertes; lembretes/e-mail não autorizados bloqueados; LLM preservado; publicação futura comprovada e cada ativação separadamente autorizada, verificável e reversível. Lead Vault demo publicado não equivale à integração real do Intelligence Node.

Prompt que substitui a seção 12:

> Leia este documento inteiro, começando pelas seções 14 e 15. Execute um plano unificado para clínica LSX/MobiMedical com financeiro EVA, Lead Vault Entrega 1 e preparação de ativação operacional controlada. Confirme o código atual e reaproveite as entregas existentes; não trate relatos históricos de PR/release como estado atual. Preserve candidatos não commitados e siga AGENTS.md/autoridades antes de editar. Use até quatro agentes com contratos fixados e arquivos sob responsabilidade exclusiva, conforme a seção 15.5. Preserve as escolhas do usuário: modelo híbrido, financeiro canônico, dependentes na tela do titular, cancelamentos/estornos pela equipe, PA por cobertura e experiência integral no domínio MobiMedical. Corrija os bloqueios clínicos/financeiros e implemente apenas lacunas do Lead Vault e dos gates. Valide localmente com dados fictícios e fornecedores simulados. Não publique, aplique migrations remotas, altere segredos/flags, importe dados reais, inicie campanhas ou realize pagamentos, mensagens e consultas reais sem autorização específica posterior. Entregue o candidato revisável e o checklist de homologação/publicação; a conclusão final pedida pelo usuário é publicação e validação autorizadas em produção, não apenas código local. Relate cedo limitações reais da LSX ou decisões comerciais ausentes, sem bloquear as frentes independentes.
