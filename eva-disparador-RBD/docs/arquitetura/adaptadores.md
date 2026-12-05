# Adaptadores de provedor externo

Objetivo: cada provedor externo fica atrás de uma interface de domínio, para trocar a infraestrutura
por partes na v2 (AWS) sem reescrever os chamadores. Nada migra agora.

## Contrato

Cada adaptador mora em `supabase/functions/_shared/providers/<nome>.ts` e tem:

- **Interface de domínio** (`EmailProvider`, ...): sem tipo do provedor vazando.
- **Implementação real** (`createResendEmailProvider`) e **falsa** (`createFakeEmailProvider`).
- **Timeout, retry e log** via `providers/core.ts` (`callProvider`). O padrão é sem retry
  (`NO_RETRY`), para não mudar comportamento; quem retenta hoje (outbox, fila) continua retentando.
- Log por falha no padrão da Eva: `message` em português, `code` estável em inglês e `context`, sem dado pessoal.
- Teste sem rede em `tests/unit/providers-<nome>.test.ts`, com prova de equivalência contra o
  código anterior.
- `core.ts` não depende de Deno: roda na Edge Function, no worker Node e no vitest.

## Situação

| Provedor                   | Adaptador            | Hoje (código espalhado)                                      | Na AWS                                                 | PR                        |
| -------------------------- | -------------------- | ------------------------------------------------------------ | ------------------------------------------------------ | ------------------------- |
| Resend (e-mail)            | `providers/email.ts` | `email-delivery.ts`                                          | Módulo do `eva-worker` (SQS), chave no Secrets Manager | este                      |
| Salvy (chips)              | pendente             | `salvy*.ts`                                                  | `eva-worker`                                           | próximo                   |
| OpenAI/LLM                 | pendente             | `platformLlm.ts`, `openai-economy.ts`, `src/lib/llm-gateway` | `eva-worker` / gateway                                 | depois                    |
| Meta e Google (conversões) | pendente             | a definir com a frente Conversões                            | `eva-worker`                                           | depois                    |
| Asaas                      | pendente             | `asaas-*.ts`, `finance-*`                                    | `eva-worker`; webhook no `eva-web`                     | depois das frentes ativas |
| LSX/MobiMedical            | pendente             | `mobmedical.ts`, `clinic-*.ts`                               | `eva-worker`                                           | depois das frentes ativas |
| UAZAPI (WhatsApp)          | pendente             | `whatsappProvider.ts`                                        | `eva-worker`                                           | depois das frentes ativas |

Asaas, LSX e WhatsApp esperam porque as frentes de status/cortesia/degustação, conciliação e
captação/abordagem estão mexendo neles.

## Como cada um vira serviço na AWS

Todos rodam no `eva-worker` (ECS Fargate) consumindo SQS; o adaptador é o único ponto que fala com
o provedor. A troca é: o chamador monta o comando, enfileira, o worker chama o adaptador real.
Segredos vêm do Secrets Manager por serviço. Flags de efeito externo (e-mail, WhatsApp, cobrança)
continuam no banco e começam desligadas. A implementação falsa é a usada em CI e homologação.
