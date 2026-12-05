# EVA — Handoff final: Lead Vault, release e ativação operacional

**Data:** 2026-09-04

**Objetivo:** consolidar o que foi entregue, o que é comprovado e o que ainda precisa ser executado para finalizar EVA com serviços operacionais, mantendo disparos de campanha dependentes de autorização explícita.

> Este documento não é uma autorização para envio de mensagem, pagamento, migração ou ativação de provedor. Cada efeito externo continua exigindo a aprovação e o recibo aplicáveis.

## 1. Estado comprovado

### PR #321 — Academy / contratos de navegação

- PR: `yattatecnologia-stack/eva-disparador#321`.
- O CI final ficou verde: 5 checks aprovados.
- A PR foi mesclada por squash em `main` no commit `295eba16782b2792b4ad1b60c810127b42d463e7`.
- A correção final ajustou somente o teste de contrato V11 para reconhecer a Academy como rota nativa protegida, em vez de entrada do mapa genérico de módulos.
- Não foram aplicadas migrations nem Edge Functions nesse release.

### Release de produção #168

- Workflow: `Deploy EVA production release #168`.
- SHA da release: `295eba16782b2792b4ad1b60c810127b42d463e7`.
- Resultado: sucesso em 8m39s.
- Recibo observado: a produção passou a servir esse SHA; o scheduler correspondente ficou ativo e a release anterior `f92a9658354f043ce7266a7affa63fed99c5cea2` ficou disponível para rollback.
- O workflow explicitamente pulou migrations e Edge Functions.
- O recibo observou aplicação saudável e ativa. Isso **não prova** o estado atual após releases posteriores.

### Drift posterior a conferir

- Em 2026-09-04, `origin/main` está em `ee528ff27cc5b3b68f5ead9a4f1619fa13e41f1f` (`fix(seller): recupera Portal de Vendas e Academy`).
- Antes de qualquer nova produção, reconciliar: SHA em produção, SHA de `origin/main`, PRs pendentes e o conteúdo efetivo de `/opt/evadisparador/production/runtime.env` e `scheduler.env`.

## 2. Lead Vault — escopo da Entrega 1

A Entrega 1 é front-end/control-plane; não deve carregar a base massiva no CRM nem fazer chamadas de campanha.

### Rota e integração de navegação

- Rota canônica: `/crm/lead-vault`.
- Reutilizar `CrmWorkspaceShell` e design system existente.
- A entrada existente de `Lead Vault` deve apontar para a rota canônica.
- Manter `/campaigns#lead-vault` apenas como compatibilidade/redirect.
- Não mexer em Auth, Finance, Voice, Academy, campanhas reais ou autoridades existentes.

### Conteúdo funcional da página

- Dados demo tipados, identificados visualmente como `DEMO_DATA`.
- Contrato/cliente `LeadDataClient` com implementação mock substituível por Intelligence Node depois.
- `externalEffects=false` para toda ação da tela.
- Overview: total, ativos, MEI, iFood, WhatsApp válido e elegíveis.
- Presets: Restaurantes iFood, Motoboys MEI, Beleza MEI, Saúde e Fit MobiMedical alto.
- Construtor de filtros e cards Universo / Contatáveis / Elegíveis.
- Abas: Visão geral, iFood, Mercados-CNAE, Geografia, Qualidade, Amostra e Segmentos salvos.
- Amostra mock paginada.
- Ações Salvar segmento, Calcular público exato e Criar campanha sem efeito externo nesta entrega.
- Testes: navegação, renderização, filtros/presets e ausência de chamadas externas.

### Integração posterior do Intelligence Node

- A troca de mock por fonte real deve ocorrer somente por `LeadDataClient`.
- Data Plane/Intelligence Node permanece leitura limitada, escopo/tenant/proveniência e minimização de PII.
- EVA decide via regras; o LLM não recebe SQL genérico, escrita direta, pagamentos ou autoridade de campanha.

## 3. Estado atual de efeitos externos

### Não foi feita a ativação operacional solicitada

O pedido de deixar integrações e automações operacionais, mantendo disparo de campanhas à espera de autorização, **não foi aplicado** em produção.

O código atual demonstra as seguintes travas:

| Mecanismo                                   | Estado/efeito atual                                                                 | Implicação                                                                                                                  |
| ------------------------------------------- | ----------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `OUTBOUND_MESSAGES_ENABLED`                 | O workflow de deploy o regrava como `false`.                                        | Follow-ups e lembretes automáticos não rodam.                                                                               |
| `WHATSAPP_CAMPAIGNS_ENABLED`                | Scheduler atual exige `OUTBOUND_MESSAGES_ENABLED=true` **e** esta flag como `true`. | Não permite preparar somente campanhas sem abrir o gate global atual.                                                       |
| `AGENT_REPLIES_ENABLED`                     | Flag independente.                                                                  | Pode habilitar respostas reativas, mas exige auditoria de provedor/filas/consentimento.                                     |
| `EMAIL_OUTBOUND_ENABLED`                    | Flag independente.                                                                  | Não deve ser ligada sem verificar campanhas, consentimento e outbox.                                                        |
| `EXTERNAL_EFFECTS` / `EVA_EXTERNAL_EFFECTS` | Manter `false` no modo atual.                                                       | O endpoint LLM local exige ambas como `false`; ligá-las globalmente pode indisponibilizar o LLM e amplia o escopo de risco. |
| Aquecedor/maturador, pagamentos e finanças  | Possuem gates próprios.                                                             | Não incluir nesta ativação.                                                                                                 |

O workflow atualmente contém uma normalização explícita de `OUTBOUND_MESSAGES_ENABLED=false` em `scheduler.env`. Logo, executar apenas um deploy normal não ativa o outbound.

## 4. Resultado de segurança desejado

O estado-alvo não é “todas as flags globais em `true`”. O estado-alvo é:

```text
EVA, CRM, Lead Vault, Éden, LLM e integrações internas: operacionais
Campanhas WhatsApp: serviço preparado, mas sem envio automático
Campanha: só pode enviar após aprovação persistida + comando explícito de início
Follow-ups e lembretes automáticos: desligados nesta fase
E-mail outbound: desligado nesta fase, salvo autorização separada
Respostas reativas de agente: somente após auditoria e canário próprio
Maturador/aquecedor, pagamentos e finanças: fora deste escopo
```

## 5. Trabalho restante — ordem obrigatória

### Bloco A — Reconciliação somente leitura

1. Confirmar SHA ativo em produção via `/readyz` e header `x-eva-release`; comparar com `origin/main`.
2. Ler sem mutar `runtime.env` e `scheduler.env`; registrar apenas nomes de flags e valores booleanos, nunca segredos.
3. Inventariar, em produção e sem PII, campanhas WhatsApp e e-mail por `status` e `approval_status`.
4. Inventariar outboxes/filas por `pending`, `sending`, `unknown`, `failed`, `suppressed` e `sent`; interromper se existirem destinos ambíguos ou não reconciliados.
5. Verificar saúde, credenciais configuradas e estado dos provedores, sem disparar teste real.
6. Registrar o snapshot como recibo de pré-ativação, com horário, SHA, contagens e operador.

**Gate A:** não seguir se houver campanha `running` + `approved`, uma fila `unknown`, pendência de reconciliação, provedor não saudável ou discrepância de SHA.

### Bloco B — Corrigir a separação de gates

1. Criar uma PR dedicada e mínima; não reaproveitar trabalho não relacionado.
2. Desacoplar o gate de campanhas do gate global de outbound. A política deve permitir:
   - `WHATSAPP_CAMPAIGNS_ENABLED=true` para disponibilizar o worker;
   - `OUTBOUND_MESSAGES_ENABLED=false` para continuar bloqueando follow-ups e lembretes;
   - envio efetivo somente após estado persistido de aprovação e início explícito.
3. Não usar `EXTERNAL_EFFECTS=true` ou `EVA_EXTERNAL_EFFECTS=true` como atalho.
4. Preservar autenticação interna/service-role no worker, escopo de empresa, allowlist de campanha/destino, consentimento, reserva atômica de destino, idempotência e recibos do provedor.
5. Adicionar testes de regressão para provar que:
   - ativar o worker não envia campanhas em `draft`, `requested`, `approved` mas não `running`, pausadas ou concluídas;
   - follow-up e appointment reminder permanecem inertes;
   - outbox pré-existente não é entregue sem a cadeia correta de autorização;
   - uma campanha autorizada exige comando de início e gera recibo auditável;
   - o LLM continua disponível com `EXTERNAL_EFFECTS=false` e `EVA_EXTERNAL_EFFECTS=false`.
6. Rodar format, typecheck, testes unitários de scheduler/outbound, migration/pgTAP quando aplicável, E2E e secret scan.

**Gate B:** PR verde, revisão de diff focada em autoridade, nenhuma migration/Edge Function inesperada e sem provider real acionado.

### Bloco C — Ativação operacional controlada

1. Fazer deploy autorizado do SHA exato de `main` pela workflow oficial.
2. Usar um input/perfil explícito de ativação controlada; não editar env manualmente sem recibo e rollback.
3. Manter:

```text
EXTERNAL_EFFECTS=false
EVA_EXTERNAL_EFFECTS=false
OUTBOUND_MESSAGES_ENABLED=false
EMAIL_OUTBOUND_ENABLED=false
FOLLOWUPS/REMINDERS=false (ou equivalente atual)
```

4. Só habilitar o worker de campanha após o Bloco A não apontar nenhuma campanha que possa sair imediatamente.
5. Validar scheduler e funções com chamadas de saúde/estado, sem publicar mensagem.
6. Testar uma campanha fictícia/fechada até `approved` e confirmar que ela não sai sem comando de início.
7. Registrar recibo de ativação: SHA, flags não secretas, healthchecks, inventário de filas antes/depois e estado de cada job.

**Gate C:** não chamar `start_blast`, não mudar uma campanha para `running`, não clicar em iniciar campanha, não chamar provedor e não liberar público antes da autorização específica do usuário.

### Bloco D — Autorização de disparo futura

Somente após autorização explícita para uma campanha identificada:

1. Definir campanha, empresa, canal, público fechado, volume, intervalo, janela, conteúdo, opt-out e responsável.
2. Reconciliar de novo a fila e o provedor imediatamente antes do início.
3. Aprovar a campanha por maker-checker e emitir comando de início auditável.
4. Iniciar em canário limitado, capturar recibos do provedor/outbox e manter kill switch disponível.
5. Pausar automaticamente ao primeiro sinal de falha, duplicidade, ausência de consentimento, erro de provedor ou limite excedido.

## 6. Fora do escopo desta execução

- Aplicar a sequência de migrations `PACKAGED_NOT_APPLIED` do Lead Data/Live Map/Voice sem reconciliação individual.
- Deploy em massa de Edge Functions.
- Alterar Auth, Finance, Academy, Voice, pagamentos, aquecedor/maturador ou dispositivos.
- Criar credenciais, alterar secrets, rotacionar chaves ou expor dados pessoais no chat/logs.
- Disparo real de WhatsApp, e-mail, SMS, voz, cobrança ou pagamento.

## 7. Comandos e provas esperadas para quem continuar

1. `git fetch origin main` e registrar `origin/main`.
2. Conferir a PR/CI do novo trabalho, não apenas a CI histórica da PR #321.
3. Conferir inputs do workflow `deploy-production.yml` antes de disparar.
4. Após deploy: provar `release_sha == origin/main == /readyz/x-eva-release`.
5. Validar uma rota autenticada relevante (Lead Vault/CRM ou Campaign Manager) no papel correto.
6. Para qualquer ativação: guardar recibo de flags não secretas, estado de jobs e contagens de fila; jamais salvar chaves, tokens, telefones ou conteúdo de mensagens neste documento.

## 8. Critério de encerramento

Esta execução estará concluída quando houver evidência de que:

- Lead Vault Entrega 1 está integrado e testado sem efeitos externos;
- produção serve o SHA aprovado e a rota autenticada esperada;
- integrações desejadas estão saudáveis e configuradas;
- campanhas permanecem inertes até aprovação + comando explícito de início;
- follow-ups, lembretes, e-mail e outros efeitos não autorizados permanecem bloqueados;
- o LLM continua disponível;
- cada gate tem rollback e recibo verificável.
