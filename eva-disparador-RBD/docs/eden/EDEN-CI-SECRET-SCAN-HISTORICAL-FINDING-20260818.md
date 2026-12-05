---
id: EDEN-CI-SECRET-SCAN-HISTORICAL-FINDING-20260818
status: APPROVED_EXECUTION_PACKAGE
owner: Eden / Terra
reviewer: Sol / Segurança
priority: P0_CI_SECURITY_GOVERNANCE
created_at: 2026-08-18
machine_contract: docs/eden/specs/eva-ci-secret-scan-historical-finding-20260818.yaml
runner: scripts/eden/eva-ci-secret-scan-reconciliation.sh
exact_ignore: .gitleaksignore
external_effects: FORBIDDEN
---

# Éden — reconciliação do achado histórico do Gitleaks sem enfraquecer a segurança

## 1. Bloqueio exposto após a correção da formatação

A correção anterior permitiu que o workflow `quality-and-staging` ultrapassasse o Prettier, o typecheck, o lint, os testes, o pgTAP, o build, o E2E e a construção da imagem. O próximo bloqueio real apareceu na etapa `Scan tracked content for secrets`.

O Gitleaks reportou:

```text
run: 32102399380
job: 95605328797
rule: generic-api-key
commit: bf4771322e066e20d4b3ddfa51d2002dc6223189
file: docs/eden/prebuild/mcp/full-control-plane-prebuild.ts
line: 600
fingerprint: bf4771322e066e20d4b3ddfa51d2002dc6223189:docs/eden/prebuild/mcp/full-control-plane-prebuild.ts:generic-api-key:600
```

O valor detectado permaneceu integralmente redigido pelo scanner e não foi exposto no Éden, nos logs adicionais ou nesta documentação.

## 2. Classificação baseada em evidência

O achado foi classificado como `HISTORICAL_FALSE_POSITIVE_METADATA_MISMATCH` com confiança alta pelos seguintes fatos verificáveis:

1. o commit apontado não alterou o arquivo apontado;
2. o blob do arquivo no commit é idêntico ao blob existente no commit pai;
3. o único arquivo alterado por aquele commit foi `docs/eden/specs/eva-mcp-live-clients-overlay-20260817.yaml`;
4. a linha 600 não existe na versão histórica do arquivo apontado;
5. a revisão do arquivo encontrou contratos, tipos, guards e defaults inertes, sem material de credencial utilizável.

Portanto, não há base para rotação de credencial, reescrita de histórico ou remoção de comportamento legítimo. A exceção adequada é o fingerprint exato emitido pelo próprio Gitleaks.

## 3. Correção mínima e fail-closed

As entradas de `.gitleaksignore` são quinze exceções por fingerprint, todas investigadas e aprovadas:

```text
bf4771322e066e20d4b3ddfa51d2002dc6223189:docs/eden/prebuild/mcp/full-control-plane-prebuild.ts:generic-api-key:600
db58fbface16951c1ff7a79bf9a07c5a6921ab52:supabase/functions/bridge-sync-user/index.ts:generic-api-key:3
80b0bc6bb2e0857adbd78dfb8f316a33183ecfcc:supabase/functions/inventory.json:generic-api-key:448
2f943bdd6f7dfd90c351952bf7442407ac9dced5:scripts/voice/activate-continuous-voice.mjs:generic-api-key:22
1efde70760f83e4cc307d47835f67030bb9c7370:supabase/tests/database/eva_campaign_reply_activation.test.sql:generic-api-key:92
6f0469f641ff9296781b273ec7eece94f65c47fd:tests/unit/patient-password-recovery-handler.test.ts:generic-api-key:121
b4b75d26f03623f811ac5fa41571decc5766a90b:tests/unit/clinic-entry-page.test.tsx:generic-api-key:20
e5ded9a5460d8d156136e08408896ec4e958ac87:supabase/tests/database/eva_grupo_de_chips.test.sql:generic-api-key:155
419a2b7d26a18c98b63202a4f6416dc80348c2da:tests/unit/paglog-acceptance.test.ts:generic-api-key:41
a45fafa58a5dadb097a245c40ad378499c94bd6f:tests/unit/scheduler-pedidos-logistics-sweep.test.ts:generic-api-key:11
616c471fa62803ca042747666878338f2121e40b:tests/unit/pedidos-whatsapp.test.ts:generic-api-key:128
000bbf1d02e162e34c1bc94172bddec67412d812:tests/unit/pedidos-logistics-partners.test.ts:generic-api-key:204
1df88d2c6cc6131eb0d57f6c3b8fcf848776dc75:tests/unit/pedidos-logistics-partners.test.ts:generic-api-key:82
e8e7af95004f83879baca5611fb99d4801b9c40d:tests/unit/pedidos-logistics-foody.test.ts:generic-api-key:26
edec56461c52f602d18e44c676a0bc425fa31713:tests/unit/mobipedidos-od-order-api-panel.test.tsx:generic-api-key:18
```

Essa decisão não permite:

- desabilitar a regra `generic-api-key`;
- ignorar o diretório `docs/eden`;
- usar wildcard;
- transformar o secret scan em warning;
- substituir o código de saída do scanner;
- aceitar outro achado por semelhança.

O segundo fingerprint foi investigado separadamente: o commit apenas adiciona `bridge-sync-user`, e a linha reportada é uma constante chamada `WORKLOAD_KEY_HASH` com digest SHA-256 de 64 hexadecimais, sem credencial operacional, token ou endpoint de autenticação. A exceção continua limitada ao commit, arquivo, regra e linha exatos.

O terceiro fingerprint é um falso positivo de metadata no catálogo de Edge Functions adicionado pelo commit Salvy `80b0bc6`. A linha reportada é uma descrição textual de credenciais mantidas no servidor, sem valor de credencial; a correção posterior apenas tornou essa descrição ainda menos ambígua. A exceção continua limitada ao commit, arquivo, regra e linha exatos.

O quarto fingerprint foi emitido no run `34058922437`, job `101555815672`, para o rótulo público e determinístico de idempotência da ativação de voz. Esse valor identifica a operação auditada e não autentica qualquer serviço. A linha histórica inteira é verificada por SHA-256 no runner; o runtime mantém o mesmo valor em uma constante pública com nome explícito. Isso evita gerar outro falso positivo no squash, sem alterar a semântica de replay. Nenhuma credencial foi observada e não há motivo para rotação. A exceção cobre apenas o fingerprint histórico, não o arquivo, a propriedade ou valores futuros.

O quinto fingerprint foi emitido no run `34177552395`, no scan do commit `1efde70760f83e4cc307d47835f67030bb9c7370`. A linha apontada pertence exclusivamente ao teste pgTAP sintético de ativação de respostas de campanha e contém um rótulo determinístico de idempotência usado para exercitar a rejeição de uma segunda autorização. A revisão confirma que o arquivo é fixture de teste, não contém credencial operacional e é revertido pela própria transação do teste. O runner fixa o SHA-256 do arquivo e da linha histórica inteira, sem registrar ou reproduzir o valor literal detectado. Não há credencial para rotação; a exceção permanece limitada ao commit, arquivo, regra e linha exatos.

O sexto fingerprint foi emitido no run `35733130618`, no scan do commit `6f0469f641ff9296781b273ec7eece94f65c47fd`. A linha apontada pertence exclusivamente ao teste unitário negativo de recuperação de senha e representa um alias sintético de CPF formatado como senha para provar que o handler o rejeita. Não há credencial operacional, token ou valor de provider. O runner fixa o SHA-256 do arquivo e da linha histórica inteira sem registrar ou reproduzir o literal detectado; a exceção cobre somente commit, arquivo, regra e linha exatos.

O sétimo fingerprint foi emitido no run `35737330486`, no scan do commit `b4b75d26f03623f811ac5fa41571decc5766a90b`. A linha apontada inicia a fixture unitária `handoffToken`; o valor sintético é devolvido apenas pelo mock da Edge Function para verificar que o fluxo de primeiro acesso não o mantém em URL, `sessionStorage` ou `localStorage`. Não há credencial operacional, token emitido por provider ou material reutilizável. O runner fixa o SHA-256 do arquivo e da linha histórica inteira sem registrar ou reproduzir o literal detectado; a exceção cobre somente commit, arquivo, regra e linha exatos.

O oitavo fingerprint foi emitido no run `40761934006`, no scan do commit `e5ded9a5460d8d156136e08408896ec4e958ac87`. A linha apontada é o rótulo de teste `idempotency_key` (valor sintético de fixture pgTAP); não é credencial e não exige rotação.

O nono fingerprint foi emitido no run `42096919948`, no scan do commit `419a2b7d26a18c98b63202a4f6416dc80348c2da`. A linha apontada é o valor inventado de `cpfToken` da bateria de aceite da Paglog (fixture, não é credencial; nenhuma rotação necessária). O literal já saiu do código, e o dono aprovou a exceção em 05/11/2026.

O décimo fingerprint foi emitido no run `42407265397`, no scan do commit `a45fafa58a5dadb097a245c40ad378499c94bd6f`. A linha apontada é a constante `SWEEP_SECRET` inventada em `tests/unit/scheduler-pedidos-logistics-sweep.test.ts`, usada só contra um Supabase falso no teste do scheduler. Não é credencial real.

O décimo primeiro fingerprint foi emitido no run `42438712924`, no scan do commit `616c471fa62803ca042747666878338f2121e40b`. A linha apontada é um código de erro sintético (`MP-...-403-...`) em `tests/unit/pedidos-whatsapp.test.ts`, usado só como fixture de teste. Não é credencial real; nenhuma rotação necessária.

O décimo segundo fingerprint veio do scan do trem 4, no commit `000bbf1d02e162e34c1bc94172bddec67412d812`. A linha apontada é token de gatilho `0123456789abcdef0123456789abcdef`, sequência hexadecimal inventada, na constante `TOKEN` do teste de rotação do token do webhook, em `tests/unit/pedidos-logistics-partners.test.ts`. É fixture de teste, valor inventado; não é credencial real, e nenhuma rotação é necessária.

O décimo terceiro fingerprint veio do scan do trem 4, no commit `1df88d2c6cc6131eb0d57f6c3b8fcf848776dc75`. A linha apontada é o mesmo token hexadecimal sequencial inventado, em `hookToken` do simulador do parceiro, em `tests/unit/pedidos-logistics-partners.test.ts`. É fixture de teste, valor inventado; não é credencial real, e nenhuma rotação é necessária.

O décimo quarto fingerprint veio do scan do trem 4, no commit `e8e7af95004f83879baca5611fb99d4801b9c40d`. A linha apontada é o mesmo token hexadecimal sequencial inventado, na constante `HOOK_TOKEN` do teste da Foody, em `tests/unit/pedidos-logistics-foody.test.ts`. É fixture de teste, valor inventado; não é credencial real, e nenhuma rotação é necessária.

O décimo quinto fingerprint veio do scan do trem 4, no commit `edec56461c52f602d18e44c676a0bc425fa31713`. A linha apontada é a constante `SECRET` inventada (`mpods_segredo-que-aparece-uma-vez-so-0001`) do teste do painel da Order API, em `tests/unit/mobipedidos-od-order-api-panel.test.tsx`. É fixture de teste, valor inventado; não é credencial real, e nenhuma rotação é necessária.

## 4. Prova executável

O runner canônico é:

```bash
bash scripts/eden/eva-ci-secret-scan-reconciliation.sh contract
bash scripts/eden/eva-ci-secret-scan-reconciliation.sh check
bash scripts/eden/eva-ci-secret-scan-reconciliation.sh verify
```

### `contract` e `check`

Validam que:

- existem somente quinze entradas não vazias no ignore;
- a entrada é exatamente o fingerprint aprovado;
- a regra `generic-api-key` não foi desabilitada;
- o commit histórico e seu pai existem no checkout completo;
- o arquivo apontado não mudou naquele commit;
- os blobs pai e filho são idênticos;
- o escopo real do commit é o YAML esperado;
- a linha reportada está fora do arquivo histórico;
- a linha do quarto achado tem exatamente o hash do rótulo público revisado;
- o pacote está ligado ao manifesto e ao runner superiores.

### `verify`

Executa novamente a mesma imagem imutável do Gitleaks sobre o intervalo histórico exato:

```text
bf4771322e066e20d4b3ddfa51d2002dc6223189^..bf4771322e066e20d4b3ddfa51d2002dc6223189
```

A verificação só passa quando o achado original deixa de reproduzir por causa do fingerprint exato. O scan geral permanece inalterado e continua falhando para qualquer outro segredo.

O modo `verify` também reexecuta os intervalos `2f943bdd6f7dfd90c351952bf7442407ac9dced5^..2f943bdd6f7dfd90c351952bf7442407ac9dced5` e `1efde70760f83e4cc307d47835f67030bb9c7370^..1efde70760f83e4cc307d47835f67030bb9c7370`, que originaram o quarto e o quinto achados. Todas as varreduras precisam terminar sem findings não reconciliados; a verificação dos hashes não substitui o scanner.

O mesmo modo também reexecuta `6f0469f641ff9296781b273ec7eece94f65c47fd^..6f0469f641ff9296781b273ec7eece94f65c47fd`, que originou o sexto achado.

O mesmo modo também reexecuta `b4b75d26f03623f811ac5fa41571decc5766a90b^..b4b75d26f03623f811ac5fa41571decc5766a90b`, que originou o sétimo achado.

O mesmo modo também reexecuta `e5ded9a5460d8d156136e08408896ec4e958ac87^..e5ded9a5460d8d156136e08408896ec4e958ac87`, que originou o oitavo achado.

O mesmo modo também reexecuta `419a2b7d26a18c98b63202a4f6416dc80348c2da^..419a2b7d26a18c98b63202a4f6416dc80348c2da`, que originou o nono achado.

O mesmo modo também reexecuta `a45fafa58a5dadb097a245c40ad378499c94bd6f^..a45fafa58a5dadb097a245c40ad378499c94bd6f`, que originou o décimo achado.

O mesmo modo também reexecuta `616c471fa62803ca042747666878338f2121e40b^..616c471fa62803ca042747666878338f2121e40b`, que originou o décimo primeiro achado.

O mesmo modo também reexecuta `000bbf1d02e162e34c1bc94172bddec67412d812^..000bbf1d02e162e34c1bc94172bddec67412d812`, que originou o décimo segundo achado.

O mesmo modo também reexecuta `1df88d2c6cc6131eb0d57f6c3b8fcf848776dc75^..1df88d2c6cc6131eb0d57f6c3b8fcf848776dc75`, que originou o décimo terceiro achado.

O mesmo modo também reexecuta `e8e7af95004f83879baca5611fb99d4801b9c40d^..e8e7af95004f83879baca5611fb99d4801b9c40d`, que originou o décimo quarto achado.

O mesmo modo também reexecuta `edec56461c52f602d18e44c676a0bc425fa31713^..edec56461c52f602d18e44c676a0bc425fa31713`, que originou o décimo quinto achado.

## 5. Integração na super implementação

Este pacote é componente obrigatório da autoridade final da EVA.

O runner superior deve bloquear `check` e `launch` quando qualquer uma destas condições não estiver satisfeita:

```text
GITLEAKS_HISTORICAL_FALSE_POSITIVE_RECONCILED
SECRET_SCAN_POLICY_NOT_WEAKENED
HISTORICAL_TRIGGER_NO_LONGER_REPRODUCES
FULL_SECRET_SCAN_REMAINS_FAIL_CLOSED
```

A correção não autoriza staging, produção, WhatsApp, e-mail operacional, ERP, Salvy, fila EVA, cobrança, comissão ou qualquer efeito financeiro.

## 6. Regra permanente do Éden

Para todo futuro achado de segredo:

```text
REAL SECRET
→ remover do código e dos artefatos ativos
→ revogar ou rotacionar a credencial
→ investigar exposição e uso
→ adicionar teste preventivo

FALSE POSITIVE COMPROVADO
→ preservar a regra do scanner
→ usar somente fingerprint exato
→ registrar evidência reproduzível
→ manter o scan geral fail-closed
```

Silenciar e-mails, reduzir o escopo do scanner ou desabilitar uma regra nunca constitui correção técnica.

## 7. Estado-alvo

```text
EVA_CI_GITLEAKS_HISTORICAL_FINDING_RECONCILED
+ SECRET_SCAN_POLICY_NOT_WEAKENED
+ FULL_QUALITY_PIPELINE_CAN_REACH_DEPENDENCY_AUDIT
```

Esse estado não significa autorização de produção nem `GO LIVE`.
