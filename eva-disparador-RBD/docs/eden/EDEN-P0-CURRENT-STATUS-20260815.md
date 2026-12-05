---
id: EDEN-P0-CURRENT-STATUS-20260815
status: IMPLEMENTATION_VERIFIED_PREFLIGHT_NOT_EXECUTED
base: main
verified_main_sha: 710589ba26086bc2d59a3e6a4f4752346043f508
gate: NO_GO_REAL_SEND
---

# P0 — estado atual para o Éden

## Correção isolada de login único — release candidate

O diagnóstico da experiência pública confirmou que a EVA já autentica diretamente pelo
Supabase, mas a entrada pública do Portal ainda exigia uma autenticação Central e emitia
SSO antes de abrir a EVA. Isso criava o segundo login percebido pelo usuário.

A correção candidata altera somente a entrada EVA do Portal para encaminhar diretamente a
`https://crm.yattatecnologia.com/login`, preservando apenas `next` interno seguro. Ela não
remove o endpoint legado `/auth/portal-session`, não altera outros produtos do Portal e não
ativa provider, sender, fila ou canário. A validação exige o contrato de rota, o formulário
Supabase, reset de senha, logout e deep links antes de qualquer deploy.

## Voz / ElevenLabs — fundação activation-ready, ainda desativada

A fundação de voz adiciona um contrato de transcrição independente de provider e um provider fake
determinístico. A flag por empresa `eva.voice_transcription` nasce desativada, sem segredo,
SDK, chamada de rede, download de mídia ou storage público **no novo caminho**. O pipeline
Evolution existente não é modificado por esta fundação e suas transcrições atuais permanecem
inalteradas. A Inbox já reconhece os estados fake/desativado para a ativação futura. A ativação
real continua dependente de revisão LGPD/retenção, bucket privado com URL assinada, cofre de
segredos, limites de custo, idempotência persistida e autorização expressa de rollout.

## Resultado confirmado

A implementação necessária para liberar o **preflight operacional somente leitura** está integrada na
`main`.

- SHA integrado: `710589ba26086bc2d59a3e6a4f4752346043f508`;
- PR #119 integrou a autorização de canário deliberadamente inerte;
- CI do PR #119 passou em banco local e qualidade completa;
- a qualidade pós-merge no SHA integrado passou;
- `deploy-staging` permaneceu `skipped`.

A autorização não habilita nenhum envio. Ela existe para registrar e auditar, de modo privado e
service-only, o escopo de um futuro canário.

## O que está protegido

A autorização de canário:

- nasce em `draft`, portanto não pode habilitar nada ao ser criada;
- possui escopo de empresa, fila, vendedora, dispositivo candidato e identidade de destino por hash;
- limita janela a uma hora e quota a 1–3;
- exige revalidação de tenant, CRM, perfil, vínculo vendedor-agente-dispositivo, identidade canônica,
  preferência e supressões;
- só pode ser armada por serviço com identidade auditável, SHA do preflight e hash de evidência;
- pode ser revogada de forma idempotente e não pode ser rearmada quando revogada;
- não contém sender, provider, HTTP, outbox, effect lock, rota ou alteração de ambiente.

## Evidência técnica

- PR [#119](https://github.com/yattatecnologia-stack/eva-disparador/pull/119): autorização inerte, 57
  verificações pgTAP;
- `eva-v11-db-local` no head aprovado: `31902721437` — sucesso;
- `quality-and-staging` no head aprovado: `31902721449` — sucesso;
- qualidade pós-merge: `31903195158` — sucesso;
- o probe `EVA unification safety gates` pode permanecer vermelho em modo `probe`: é
  fail-closed/read-only e não equivale a deploy ou aprovação de envio.

## Estado operacional atual

| Item                         | Estado                                                     |
| ---------------------------- | ---------------------------------------------------------- |
| Código e CI                  | Verificados na main                                        |
| Preflight de duas vendedoras | Pronto para execução, ainda não executado no ambiente-alvo |
| Migração no ambiente-alvo    | Não aplicada por esta entrega                              |
| Deploy/staging               | Não executado                                              |
| Provider, sender e fila real | Desabilitados                                              |
| Canário e venda real         | Não autorizados                                            |

## Próximo passo autorizado tecnicamente

O próximo passo é **operacional e somente leitura**: executar o preflight com uma conexão de operador
protegida, uma fila ativa e os UUIDs de duas vendedoras distintas.

O resultado esperado é redigido, sem IDs, telefones ou segredos, e deve manter:

```text
real_send_authorized=false
```

Para que o preflight exista no ambiente-alvo, a migration correspondente deve primeiro ser aplicada
por um processo de release explicitamente autorizado. Esta atualização não aplica migrations remotas,
não faz deploy e não chama provider.

## Gate para envio real

O gate permanece `NO_GO_REAL_SEND`. Antes de qualquer teste com pessoas reais, ainda são obrigatórios:

1. preflight real read-only aprovado para duas cadeias independentes;
2. autoridade/sender real transacional, com CAS e lock de efeito antes da rede;
3. integração de recibo/reconciliação real, com `delivery_unknown` sem reenvio automático;
4. autorização de canário com allowlist, janela, quota, kill switch e monitoramento;
5. GO explícito do responsável para uma tentativa limitada.

Nenhuma dessas condições é inferida a partir de CI verde ou do registro `draft`.
