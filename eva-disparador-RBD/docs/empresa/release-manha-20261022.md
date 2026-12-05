# Release da manhã — 22/10/2026 (para o Ederson)

Preparado durante a noite. Nada foi mesclado, publicado ou configurado em produção.
Produção está no SHA `edd318d0`. O `main` (`e2568d6c`) tem dois escopos ainda não publicados:
`eva_edge_reimplantacao_20261020` (39 Edge Functions) e `eva_permissoes_authenticated_20261020` (migration).

A release vem em duas partes:

- **Parte A, antes das 11h.** Portal e financeiro, **sem migration nova**. É o PR "trem A", que já junta 8 PRs com os conflitos resolvidos.
- **Parte B, depois da reunião.** Venda MobiMedical com 9 migrations. Depende de um PR de escopo no `deploy-production.yml` que eu não consegui criar (veja a seção B0).

**Só com a parte A, o portal fica com:**

- login por CPF + PIN e entrada pelo WhatsApp, como hoje;
- botão "Trocar PIN" (#620);
- OTP sem revelar se o CPF existe (#615);
- textos novos (#624);
- validade da LSX no dia de São Paulo (#580);
- baixa do Asaas resistente a config ruim da LSX (#612);
- ativação do Asaas destravada (#606);
- MCP desligado (#639).

**Depende da parte B:**

- página pública de planos (#623);
- aceite de proposta por paciente novo (#610);
- link do Agente 4 (#622);
- tela do vendedor (#628);
- dependente só depois do pagamento (#609);
- flag do arrependimento (#604);
- multa (#632);
- escopos do WhatsApp (#619);
- Inbox "Sem atendente" (#627).

## Regras que valem para os dois deploys

- Todo run do `deploy-production.yml` exige três coisas:
  - `release_sha` igual ao topo do `main`;
  - run disparado com `--ref main`;
  - para os escopos, o CI do `main` verde (evento push) nesse SHA.
- **Ninguém mescla nada no `main` do passo A1 até o fim do A5.** O mesmo vale do B2 até o B5.
- As migrations entram em ordem de timestamp. A Supabase recusa uma migration mais antiga que a última já aplicada.
  - Se um PR com timestamp **menor** ficar de fora (por exemplo o #607, `20261022040000`), ele precisa ser **renumerado** antes de entrar depois.
  - Os PRs de plataforma com `20261021…` (#593, #595, #596, #599, #600, #602, #603, #616, #625, #626, #629, #630, #633–#635) também. Se entrarem depois da parte B, precisam de timestamp novo, maior que `20261023110800`.
- Para pegar o SHA do `main` depois do merge:

```bash
gh api repos/yattatecnologia/eva-disparador/commits/main --jq .sha
```

---

## Parte A — mínimo para o portal às 11h

### A0. Decidir antes do deploy: o estado "consumers" na VPS (só o dono)

O roteiro do Asaas (seção 2) diz que a ativação de 19/10 parou no meio. O `runtime.env` e o `scheduler.env` **já têm** estes valores:

- `EVA_ASAAS_INBOX_WORKER_ENABLED=true`
- `EVA_CLINIC_REAL_EFFECTS=1`
- `EVA_CLINIC_FINANCIAL_SYNC_ENABLED=true`
- `EVA_CLINIC_SUSPENSION_MODE=provider_toggle`

Os containers de hoje ainda **não** carregaram esses valores. O deploy de aplicação do passo A4 carrega. A partir daí, a baixa automática do Asaas e os efeitos reais na LSX (suspender e reativar paciente) ficam ligados.

Não há venda real, então não deve haver o que processar. Se você **não** quiser isso ligado hoje, faça antes do A4 a seção 5 do roteiro ("Desfazer o estado parcial"). Para conferir, use o passo 0 do roteiro: são comandos só de leitura, rodados na VPS.

### A1. Mesclar o PR do trem A (fast-forward; senão merge commit, **nunca** squash)

PR **#648** "Release A (manhã): portal e financeiro sem migration", branch `claude/release-trem-a-20261022`.

O trem A parte exatamente do `main` atual (`e2568d6c`). Por isso o preferido é o fast-forward: o `main` passa a ser o próprio head do PR, o SHA é conhecido antes do merge e o CI do PR já rodou nesse commit. Confirme antes que o `main` ainda é `e2568d6c` e que o CI do #648 está verde.

```bash
gh api -X PATCH repos/yattatecnologia/eva-disparador/git/refs/heads/main -f sha=<HEAD do #648> -F force=false
```

`force=false` faz o GitHub recusar se não for fast-forward. Nesse caso, use "Create a merge commit" na tela do PR e pegue o SHA novo com o comando da seção de regras. Em qualquer dos dois casos, o GitHub marca como mesclados o #648 e os 8 PRs que estão dentro:

| PR   | Motivo (1 linha)                                                                                                    |
| ---- | ------------------------------------------------------------------------------------------------------------------- |
| #639 | Deploy deixa o MCP seguir o `runtime.env`; sem a linha, sai desligado (decisão de 22/10)                            |
| #606 | A ativação do Asaas não quebra mais quando gravar um secret sobe a versão das funções                               |
| #580 | A validade do plano na LSX passa a ser o dia de São Paulo (antes dava 1 dia a mais); pré-requisito do #607          |
| #612 | Config inválida da LSX não derruba mais a baixa do Asaas, e a tela Clínica mostra a sincronização (teste corrigido) |
| #608 | O IP do paciente vem só de cabeçalho válido; o comportamento é o mesmo de hoje até configurar a variável (A6)       |
| #615 | `/otp/request` responde sem esperar o WhatsApp, então o tempo não revela mais se o CPF existe                       |
| #620 | Botão "Trocar PIN" no portal, com código do WhatsApp antes (decisão PIN + OTP)                                      |
| #624 | Textos do portal com o próximo passo e `/cliente/empresa` sem beco                                                  |

Conflito já resolvido no trem: #608 × #615 em `src/lib/patient-auth-server.ts`.

Depois do merge, **espere o CI do `main` ficar verde** no SHA novo. Para acompanhar:

```bash
gh run list --workflow ci.yml --branch main --limit 3
```

### A2. Edge Functions do main (escopo que já existe)

Este escopo publica as 39 funções desatualizadas. Inclui a `eva-clinic-readiness`, que recebe as mudanças do #612 e do #580.

```bash
gh workflow run deploy-production.yml --ref main -f release_sha=<SHA> -f edge_manifest=eva_edge_reimplantacao_20261020 -f deploy_edge_functions=true -f apply_migrations=false -f preview_migrations=false -f deploy_application=false -f runtime_recreate=false -f mutate_runtime_environment=false -f rotate_scheduler_secret=false -f retire_private_llm=false -f configure_clinic_patient_return=false -f activate_aiqfome_catalog_canary=false -f activate_patient_registration=false
```

**Conferir:** o run fica verde e tem o artefato `edge-function-inventory-<SHA>`.

### A3. Preview do escopo do checkout (só leitura)

```bash
gh workflow run deploy-production.yml --ref main -f release_sha=<SHA> -f edge_manifest=patient_plan_checkout_20261007 -f preview_migrations=true -f apply_migrations=false -f deploy_edge_functions=false -f deploy_application=false -f runtime_recreate=false -f mutate_runtime_environment=false -f rotate_scheduler_secret=false -f retire_private_llm=false -f configure_clinic_patient_return=false -f activate_aiqfome_catalog_canary=false -f activate_patient_registration=false
```

**Conferir:** run verde. O recibo `pr156-migration-reconciliation-<SHA>` não mostra nenhuma migration pendente nova. As 7 migrations desse escopo já estão em prod desde 19/10.

### A4. Edge Functions do checkout + aplicação

A trava do escopo exige `apply_migrations`, `deploy_edge_functions` e `deploy_application` juntos. O roteiro do Asaas dizia `apply_migrations: false`, mas a trava recusa esse valor. Este é o mesmo formato do run de 19/10 (`39343676596`).

O run publica:

- `asaas-payment-inbox-worker`, com #612, #580 e #606;
- `eva-clinic-emergency-session`, com #580;
- `asaas-webhook`, `eva-patient-plan-checkout`, `eva-clinic-patient-onboarding` e `eva-finance-mobimedical-plan-offers`;
- o frontend e o agendador do SHA.

```bash
gh workflow run deploy-production.yml --ref main -f release_sha=<SHA> -f edge_manifest=patient_plan_checkout_20261007 -f apply_migrations=true -f deploy_edge_functions=true -f deploy_application=true -f preview_migrations=false -f runtime_recreate=false -f mutate_runtime_environment=false -f rotate_scheduler_secret=false -f retire_private_llm=false -f configure_clinic_patient_return=false -f activate_aiqfome_catalog_canary=false -f activate_patient_registration=false
```

`mutate_runtime_environment` fica `false`. Com `true`, o runtime.env seria refeito a partir do container antigo, e isso apagaria as chaves de "consumers".

### A5. Conferir (depois do A4)

1. `/readyz` responde 200, `{"status":"ok"}` e o header `X-Eva-Release` igual ao SHA:

```bash
curl -s -D - https://crm.yattatecnologia.com/readyz
```

2. Os dois hosts com o SHA certo. Este workflow é só de leitura:

```bash
gh workflow run verify-production-public.yml --ref main -f release_sha=<SHA>
```

Observação: `/releasez` não existe. A rota cai no HTML da SPA. A conferência de release é o header `X-Eva-Release` mais os labels dos containers.

3. Na VPS, os containers web e scheduler estão `healthy` e com o label `com.yatta.eva.release=<SHA>`. Para ver o SHA do container ativo:

```bash
docker inspect "$(cat /opt/evadisparador/production/releases/active-container)" --format '{{index .Config.Labels "com.yatta.eva.release"}}'
```

4. MCP desligado: `https://crm.yattatecnologia.com/mcp` responde 404 ou recusa. Isso vale se o `runtime.env` não tiver `MCP_ENABLED=true`.
5. Portal (`https://paciente.yattatecnologia.com`), num celular:
   - entrar com CPF + PIN;
   - entrar sem PIN (código no WhatsApp);
   - abrir "Trocar PIN" e voltar sem trocar;
   - ver plano/financeiro;
   - abrir uma consulta de teste no pronto atendimento, se fizer parte da reunião.
6. Tela Clínica EVA (`/clinica`): a linha "Sincronização com a LSX" aparece. Se aparecer "Pendente", a config da LSX está incompleta (A6).

Se algo falhar: **corrigir para frente**, com commit novo e SHA novo. Nada de rollback para SHA antigo.

### A6. Configurações que só o dono faz (podem ficar para depois das 11h)

1. **IP real do paciente (#608), opcional hoje.** Hoje todo mundo divide o balde "unknown", que é o mesmo comportamento de antes. Para ligar:
   - Na VPS, confira que o Traefik não confia em cabeçalho do cliente. Este comando não deve mostrar `insecure: true` nem `trustedIPs` aberto:

```bash
grep -rn -A3 forwardedHeaders /etc/easypanel/traefik/
```

- Ponha `EVA_PATIENT_AUTH_TRUSTED_IP_HEADER=x-real-ip` no `/opt/evadisparador/production/runtime.env`, mantendo o chmod 600.
- Recarregue com `runtime_recreate` do mesmo SHA:
  - `runtime_recreate=true`;
  - `runtime_recreate_confirmation=RECREATE_EVA_RUNTIME_SAME_SHA`;
  - `runtime_recreate_spec` = JSON com `actorUserId`, `authorizationReference` e `reason`.
- Se houver Cloudflare na frente, use `cf-connecting-ip`.

2. **MCP:** não precisa fazer nada. Para ligar um dia, ponha `MCP_ENABLED=true` no runtime.env e recrie.
3. **Ativação do PIX/Asaas da MobiMedical:** roteiro `venda-checkout-asaas-roteiro.md` (notas da sessão), a partir do Passo 3.
   - O deploy do A4 é o Passo 2 do roteiro.
   - Passo 3: `activate-patient-finance.yml` com `mode: preflight`. Use:
     - `release_sha` = o mesmo SHA;
     - `owner_reference_id: 886850d2-58e2-44c7-b06a-db3e89312f1a`;
     - `lsx_suspension_mode: owner_attested_lsx_permission`;
     - a frase de atestação;
     - `lsx_attestation_date: 2026-10-16`.
       Esperado: `PREFLIGHT_PASSED`.
   - Passo 4: `mode: activate`, `confirmation: ENABLE_MOBIMEDICAL_FINANCE_ONLY`. Esperado: `ACTIVATED`.
   - **Faça antes de qualquer merge da parte B.** A ativação exige `release_sha` = topo do main = SHA no ar.
   - Antes, confira no painel do Asaas que o webhook tem `PAYMENT_RECEIVED`, `PAYMENT_OVERDUE`, `PAYMENT_REFUNDED` e `PAYMENT_DELETED`.
   - Venda teste real pequena (cria cobrança real): é decisão sua.
4. **Readiness da LSX:** conferir `EVA_CLINIC_FINANCIAL_SYNC_ENABLED`, `EVA_CLINIC_REAL_EFFECTS`, `EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION` e `EVA_CLINIC_SUSPENSION_MODE` até a tela mostrar "Verificado". Com o #612, uma config inválida não derruba a baixa. Mas a LSX fica sem suspender ninguém, e o único aviso é essa linha.

---

## Parte B — venda MobiMedical (depois da reunião)

### B0. Bloqueio: PR de escopo no workflow

O deploy de migrations exige um escopo no `deploy-production.yml`, com 6 pontos:

- opção;
- `case`;
- trava;
- manifesto;
- certificação do main;
- domínio de reconciliação.

Também exige o manifesto, o domínio no pacote PR156, o mapa de reconciliação e os testes. Desenhei **um escopo só**, `eva_venda_mobimedical_20261022`, com as 9 migrations da venda e as Edge Functions afetadas. Assim são 2 runs (preview → apply), em vez de 2 por PR.

**O classificador de permissões desta sessão bloqueou a edição do `deploy-production.yml`.** Depois bloqueou também o commit do trem B. Não contornei.

Ficou pronto nas notas da sessão (`side-session-notes/…/release-manha/`):

- `trem-b-escopo-consolidado-sem-workflow.patch`: manifesto, domínio do pacote, mapa e teste de reconciliação, e remoção dos 3 escopos avulsos (#610/#622/#628). Base: `claude/release-trem-b-20261022` (já publicada, com os merges do trem B).
- `aplicar-escopo-workflow.cjs`: insere os 6 pontos no workflow. Trava: preview só lê; apply = migrations + Edge Functions + aplicação.

**Atenção:** a branch `claude/release-trem-b-20261022` e o patch ainda incluem o #613. Ao terminar o trem B:

- refaça a branch sem o merge do #613;
- tire `20261022080000` do escopo;
- tire `transfer-on-pause` da lista de Edge Functions.

**O que você decide:**

- liberar a permissão para uma sessão terminar o PR do trem B; ou
- aplicar o patch e o script você mesmo e abrir o PR.

O CI desse PR precisa ficar verde antes do merge.

### B1. PRs que entram na parte B (ordem = ordem dos timestamps)

| Ordem | PR   | Migration        | Veredito e motivo                                                                                                                                            |
| ----- | ---- | ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 0     | main | `20261020240000` | Já no main: escopo `eva_permissoes_authenticated_20261020` (aba Histórico do lead / plano de chips). Rodar **antes** das migrations de 22/10                 |
| 1     | #610 | `20261023110000` | Mesclar: vendedor manda proposta e paciente recém-cadastrado consegue aceitar                                                                                |
| 2     | #622 | `20261023110100` | Mesclar: Agente 4 manda o link assinado do portal. Depois, rodar os blocos A e B de `scripts/eden-v2/sql/20261022-agente4-fidelidade-link.sql`               |
| 3     | #628 | `20261023110200` | Mesclar: razão social igual ao portal, "sem adesão" e "consulta grátis" na tela (CI corrigido: `plan(28)`)                                                   |
| 4     | #609 | `20261023110300` | Mesclar: dependente só depois do pagamento, barrado no banco                                                                                                 |
| 5     | #604 | `20261023110400` | Mesclar: arrependimento de 7 dias por flag, ligada até o advogado                                                                                            |
| 6     | #632 | `20261023110500` | Mesclar se o CI ficar verde (corrigi 2 erros esta noite); flag `eva.contract_fine_collection_retries` desligada                                              |
| 7     | #619 | `20261023110600` | Mesclar: diretoria cria escopos e allowlist do WhatsApp pela tela (corrigi o `$$`). Depois, script do SPIN (blocos 0, A, B) e "Ativar atendimento" do chip01 |
| 8     | #627 | `20261023110700` | Mesclar: mensagem sem agente vai para o Inbox "Sem atendente"                                                                                                |
| 9     | #623 | `20261023110800` | Mesclar: página pública de planos antes do login (CI corrigido; conflito com #620 resolvido no trem B)                                                       |

Edge Functions do escopo: `process-message` (#622), `asaas-payment-inbox-worker` (#632), `evolution-webhook` e `uazapi-webhook` (#627).

### B2–B5. Deploy da parte B (quando o PR de escopo estiver mesclado e o CI do main verde)

1. **B2.** Preview e apply das permissões:
   - preview: `edge_manifest=eva_permissoes_authenticated_20261020` com `preview_migrations=true` e todo o resto `false`;
   - apply: mesmo escopo com `apply_migrations=true`, `preview_migrations=false` e o resto `false`.
2. **B3.** Preview da venda: `edge_manifest=eva_venda_mobimedical_20261022`, `preview_migrations=true`, resto `false`. Conferir no recibo que estão pendentes só as 9 versões, em ordem.
3. **B4.** Apply da venda: o mesmo escopo com `apply_migrations=true`, `deploy_edge_functions=true`, `deploy_application=true`, `preview_migrations=false` e o resto `false`.
4. **B5.** Conferir:
   - igual ao A5 (`/readyz`, `verify-production-public.yml`, labels);
   - `https://paciente.yattatecnologia.com/` mostra a página de planos com preços (`/api/patient-public/plans` dá 200);
   - aceite de proposta por um paciente novo, de ponta a ponta;
   - tela do vendedor com "sem adesão";
   - Inbox "Sem atendente";
   - quadro de escopos em `/integracoes`.

### B6. Depois do B4 (só o dono)

- Scripts de dados (cada um uma vez, à mão): `20261022-agente4-fidelidade-link.sql` (A e B) e `20261022-spin-receptivo-chip01.sql` (0, A e B). Depois, "Ativar atendimento" no chip01.
- Campanha do Agente 4 na segunda, em volume baixo: `docs/empresa/operacao-diaria.md` §14 B. O link só sai com escopo `campaign_reply` vivo.
- Flags `whatsapp` e `whatsapp_agent_reply`: continuam com você.
- Multa (#632): a flag `eva.contract_fine_collection_retries` continua desligada até você validar no sandbox o `POST /v3/payments/{id}` só com `dueDate`.

---

## O que NÃO entra hoje e por quê

| PR                           | Motivo                                                                                                                                                                                                                                                                             |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| #607                         | **Bug real:** uma renovação paga adiantada não chega ao dependente. Ele fica suspenso na LSX à meia-noite do novo ciclo. Também tem 2 falhas de teste e falta o domínio no pacote. A 1ª renovação real é ~26/11. Quando entrar, renumerar `20261022040000`                         |
| #621, #631                   | **Bug real no #621:** um dependente removido pode continuar ATIVO na LSX (a versão do CANCELADO antigo já está VERIFIED). O #631 está empilhado nele e tem o teste quebrado. Renumerar depois                                                                                      |
| #613                         | Corrigi o `empresa_id`, mas o pgTAP ainda falha no teste 8 (lead que já tem vendedor recebe evento de auditoria). Precisa de investigação. Renumerar `20261022080000` se a venda já tiver entrado                                                                                  |
| #617, #618                   | Faturado com aprovação da diretoria: área financeira, rascunho, precisa de revisão humana. Decisão pendente: `max_lives` vale por contrato ou por CNPJ? Até lá, vendedor não envia pós-pago. O #618 só depois do #617. Timestamp `20261022100000` continua maior que os da parte B |
| #625, #633, #634, #635       | Cobrança genérica: decisão do dono, não agora                                                                                                                                                                                                                                      |
| #629, #630                   | MobiPedidos no banco: decisão do dono, não agora                                                                                                                                                                                                                                   |
| #601                         | GestorFlow (só doc): não agora                                                                                                                                                                                                                                                     |
| #595, #599, #600, #616, #603 | Registro central / plataforma: depois da venda, e com timestamps `20261021…` **renumerados**                                                                                                                                                                                       |
| #596, #597, #598, #605       | Plataforma (`eva_today`, UI, validador, limpeza): depois da venda, se verdes. O #596 precisa de renumeração                                                                                                                                                                        |
| #593, #602, #626             | Identidade única, saúde dos sistemas, kit de produto: depois da venda, com renumeração                                                                                                                                                                                             |
| #585, #586, #406             | Fechar sem merge: substituídos por #610, #604 e main                                                                                                                                                                                                                               |
| #611, #594, #614             | Só docs: podem entrar quando quiser. O #614 conflita com o #604 em `docs/empresa/README.md` e `company-docs.ts`                                                                                                                                                                    |

## Achados de revisão que não bloqueiam (follow-ups)

- **#620:** o CPF não vem preenchido nem travado no "Trocar PIN". Sugestão: preencher com o da sessão.
- **#608:** IPv6 por endereço inteiro (sugestão: prefixo /64). Risco de CGNAT no rate limit do Traefik (120/min por IP, contando `/assets`).
- **#623:**
  - paciente logado que abre `/` cai nos planos, não no portal;
  - falta pgTAP de GRANT da RPC nova;
  - a comparação de host é exata (com porta ou maiúscula dá 404).
- **#612:** a tela mostra só "Pendente", sem o código do erro da config da LSX.
- **#609:** quem abandonou o próprio checkout sem pagar não vira dependente de outra pessoa (o contrato `draft` conta).
- **#610:** o `pg_advisory_xact_lock` vem depois das checagens. Há uma janela pequena de corrida, sem vazamento entre empresas.
- **#622:** o prompt tirou "e recebe o valor de volta" do arrependimento. E como responder a MEI?
- **#628:** a regra da razão social está duplicada em vez de chamar `private.eva_patient_plan_company_input_valid`.
- **#632:**
  - "3 rodadas" = PIX original + 2 remarcações. Confirmar se é isso que você quis;
  - com o permit do checkout desligado, nem o passo só de banco avança.
- **#604:** confirmar que o 7º dia inteiro em São Paulo está coberto (comparação date × timestamptz).
