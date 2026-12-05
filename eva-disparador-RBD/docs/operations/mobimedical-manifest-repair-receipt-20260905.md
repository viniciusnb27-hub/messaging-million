# Correção do pacote após CI 33943107604

## Resultado local

- Base: `95ec8196b90cd958ab5187d902a44fc29da97a5b`.
- Causa: dez migrations forward ausentes do manifesto canônico. O CI parou antes da certificação integral; staging foi ignorado e produção não foi publicada.
- Correção: dez prefixos registrados nos domínios existentes, sem alterar baseline, reconciliador ou preflight.
- Funções de despacho, recuperação e simuladores corrigidos incluídas na união de deployment. As três funções user-JWT sem declaração explícita no config agora têm `verify_jwt = true`, conforme inventário existente.
- `node scripts/eden/eva-pr156-final-static-preflight.mjs`: PASS, 114 migrations e 29 Edge Functions empacotadas após a correção adicional de reserva atômica; efeitos continuam false.
- `node --test tests/mobimedical-manifest-repair.test.mjs`: 17 PASS. Os casos negativos executam o preflight real, substituindo somente leituras candidatas do manifesto/config, sem escrever no checkout; também rejeitam desligamento de JWT nas três entradas explícitas.
- `node scripts/validate-edge-functions.mjs`: PASS, 77 funções inventariadas.
- `deno@2.9.6 check --no-config --no-lock --node-modules-dir=none`: PASS nos sete handlers `eva-clinic-appointment`, `simulator-mobmedical`, `simulator-clinic-create`, `check-webhook`, `blast-processor`, `email-delivery-worker` e `email-campaigns` (checagem estática, não publicação).
- `eslint tests/mobimedical-manifest-repair.test.mjs`: PASS.

## Revisão paralela e bloqueios de publicação

Terra revisou domínio/dependências e ciclo de dispatch; Luna revisou Academy/identidade contra as migrations reais. Não houve teste de provider ou efeito externo.

1. **Reserva finita legacy — corrigida localmente:** nova migration `20260905144808` e handler usam reserva + validação + autorização final dentro de subtransação. Denial/error desfaz a reserva antes do provider. Dispositivo é escolhido primeiro; nenhuma devolução ocorre após sucesso da RPC/transporte. Nove cenários PostgreSQL isolados passaram. Ver `mobimedical-reservation-atomic-receipt-20260905.md`; permanece necessária certificação de schema integral.
2. **Ownership da fila — corrigida localmente:** blast-contact e reconcile-delivery usam transições condicionadas por claim/status/fila. Testes comportamentais verificam sucessor preservado e controles legítimos. Ver `mobimedical-queue-ownership-receipt-20260905.md`; não implica prova de relógio sincronizado/lease baseada no tempo do banco.
3. **Academy/identidade:** revisão estática não encontrou quebra de assinatura ou ordem. Fixtures isoladas anteriores não substituem pgTAP comportamental contra schema integral. Invariantes de enrollment empresa/curso e módulos despublicados precisam de prova; não mudar conteúdo ou nota mínima aprovada para contornar o problema.
4. **Integração de negócio:** faltam prova técnica acessível do contrato LSX de beneficiário/sessão no domínio MobiMedical, planos oficiais com cobertura/dependentes/quota/validade/liberação financeira e autoridade do conteúdo Academy. Não inferir essas políticas de exemplos ou homologação.
5. **Financeiro:** inbox/normalização não demonstram cobrança, webhook público vinculado a conta/empresa, ledger e benefício ponta a ponta.

## Próximo gate

Certificação remota deve usar o novo SHA contendo manifesto e respectivas migrations. Depois: reconciliação/dry run, provas autenticadas e canário autorizado. Não iniciar deploy-production com compatibilidade HIGH/UNKNOWN aberta. Campanhas permanecem pausadas. Este receipt não é autorização para disparar, cobrar ou executar consulta real.

Estado: `LOCAL_MANIFEST_FIXED_RELEASE_BLOCKED`. O handoff completo permanece em `MOBIMEDICAL-REMOTE-CONTINUATION-20260905.md`; este registro acrescenta o diagnóstico do primeiro CI e da revisão paralela, sem substituir o escopo restante.
