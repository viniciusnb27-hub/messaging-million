---
titulo: WhatsApp e chips
resumo: Agentes de IA (SPIN, Agente 4), chips, código de acesso (OTP), campanhas e as chaves de segurança.
icone: message
---

# WhatsApp e chips

O WhatsApp é por onde a EVA vende. Cada **chip** é um número de WhatsApp conectado à EVA pela **UAZAPI** (um "aparelho conectado" a um celular real). Cada **agente** é um vendedor virtual: texto de instruções (prompt), modelo de IA, chips em rodízio, funil e regra de transferência.

## Quem é quem no WhatsApp (23/10/2026)

| Peça                                 | O que faz                                                                                               | Estado                                      |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------- | ------------------------------------------- |
| **chip01**                           | Número principal da MobiMedical: atende, manda o código de acesso do portal e vai receber a 1ª campanha | Conectado                                   |
| **SPIN** (Agente IA 2 - Vendas SPIN) | Agente **receptivo**: responde quem chama espontaneamente no chip01                                     | **Ligado** até 21/01/2027 (escopo contínuo) |
| **Agente 4**                         | Agente de **prospecção** B2C: dispara a campanha e responde quem responder                              | **Não ligado**; campanha piloto pausada     |
| **OTP**                              | Código de acesso do portal do paciente, enviado pelo WhatsApp                                           | Sai pelo chip01 (a rota de OTP tem 1 chip)  |

```mermaid
flowchart TD
  A([Mensagem chega no chip]) --> B{Tem agente receptivo ativo?}
  B -- não --> X[Mensagem descartada]
  B -- sim --> C[IA responde: process-message]
  C --> D{Cliente pediu SAIR?}
  D -- sim --> O([Opt-out: nunca mais recebe])
  D -- não --> E{Precisa de pessoa?}
  E -- sim --> F[Transfere: IA para de responder]
  F --> G([Vendedor assume no Inbox])
  E -- não --> H([Cliente vai ao portal e paga])
```

> [!ATENCAO]
> **Mensagem espontânea num chip sem agente receptivo ativo é descartada** e não aparece no Inbox. Antes de divulgar um número novo, ligue um agente receptivo nele.

## As chaves que seguram o WhatsApp

Tudo o que manda mensagem por iniciativa da EVA nasce **desligado**. As chaves moram no `scheduler.env` da VPS e só mudam pelo workflow `set-reactive-whatsapp-scheduler.yml`.

| Chave                        | O que liga                                          | Hoje                                                  |
| ---------------------------- | --------------------------------------------------- | ----------------------------------------------------- |
| `AGENT_REPLIES_ENABLED`      | A IA responder quem escreveu                        | **ligada**                                            |
| `WHATSAPP_CAMPAIGNS_ENABLED` | O envio de campanhas (`blast-processor`)            | desligada                                             |
| `OUTBOUND_MESSAGES_ENABLED`  | Follow-ups e lembretes automáticos para toda a base | desligada (o workflow recusa ligar junto da campanha) |

Além delas, cada resposta da IA precisa de um **escopo de resposta** (autorização com prazo, por chip ou por campanha) e o efeito externo `whatsapp` precisa estar liberado para a empresa. Cada clique de liberação fica registrado (`eva_commands` e `eva_event_ledger`).

## Ligar a campanha do Agente 4

O passo a passo exato está na [Operação diária, item 14](../empresa/operacao-diaria.md). O resumo:

1. Criar a campanha em **Comercial → Campanhas** (agente 4, chip01, lista pequena). Não iniciar.
2. Teto do chip01: **30 por dia nos 3 primeiros dias**, depois no máximo 50.
3. **Autorizar os números** e **autorizar as respostas** no quadro **Atendimento pelo WhatsApp** (`/integracoes`, só o dono vê).
4. Ligar `WHATSAPP_CAMPAIGNS_ENABLED` pelo workflow, mantendo `OUTBOUND_MESSAGES_ENABLED=false`.
5. Iniciar na tela e acompanhar a primeira hora no Inbox.

> [!PENDENTE]
> **Iniciar a campanha do Agente 4.** Só o dono da campanha consegue iniciá-la (o banco exige que quem inicia seja quem criou), e todos os contatos pendentes precisam estar na lista autorizada. Decisão do dono de 22/10: ligar na segunda 26/10, no chip01.

**Pare na hora** se: o chip cair ou o WhatsApp avisar restrição; mais de 10% de falha de entrega no dia; mais de 3% de pedidos de saída; alguém falar em denúncia; menos de 2% de respostas depois de 100 envios.

> [!ATENCAO]
> **Risco de bloqueio do número.** O chip01 atende os clientes **e** manda o código do portal. Se a Meta bloquear o chip01, param o atendimento e o cadastro no portal. Por isso o teto começa baixo e a meta é tirar o disparo do chip01 com chips novos.

## Ciclo de vida de um chip

```mermaid
flowchart TD
  A([Comprado: Salvy ou físico]) --> B[WhatsApp Business instalado]
  B --> C[Instância UAZAPI em Chips]
  C --> D[Conectado por QR Code]
  D --> E[Maturação: dias 1 a 3]
  E --> F[Rampa: 20, 50, 80, 120 por dia]
  F --> G[Ativo no rodízio de um agente]
  G -- "celular offline ou banido" --> H[Desconectado]
  H -- "reconectar por QR" --> D
  G --> I[Draining: só termina conversas]
  I --> J([Bloqueado / aposentado])
```

- Nunca passe de **120 mensagens por dia** num chip na rampa (nunca 200).
- Compra de número Salvy: **1 chip de teste**, aquecido por 7 dias; depois 3 a 5 chips.
- Aquecimento pode ser feito pelo **Automind (Yatta Aquecimento)**: entrar é sempre um clique do dono.

## O que vem a seguir: grupo de chips e roteador

Quatro recursos estão no banco. O padrão global de todos é desligado; o estado na MobiMedical (conferido no banco em 05/11/2026) está na tabela. Para ligar ou desligar use `eva_admin_set_feature_flag`, que exige motivo e fica auditado:

| Chave                        | O que faz                                                              | MobiMedical            |
| ---------------------------- | ---------------------------------------------------------------------- | ---------------------- |
| `eva.chips_conversa_cliente` | Uma conversa por cliente, mesmo que ele fale por chips diferentes      | desligada              |
| `eva.chips_pool`             | Grupo de chips com cota de disparo compartilhada                       | **ligada** desde 26/10 |
| `eva.chips_roteador`         | Roteador com troca automática de chip (failover) e rota própria do OTP | **ligada** desde 27/10 |
| `eva.chips_agente_por_tipo`  | Agente diferente por tipo de cliente                                   | desligada              |

Com o grupo e o roteador ligados, o grupo de chips (`private.eva_chip_pool_members`) estava **vazio** na conferência de 05/11: enquanto nenhum chip estiver nele, o roteador não troca de chip.

> [!PENDENTE]
> Quando colocar os chips aquecidos no grupo e quantos chips novos comprar. O roteador só traz ganho depois que houver chips aquecidos no grupo.

## Opt-out e consentimento

- Quem manda SAIR, PARAR, PARE, CANCELAR ou "não quero mais receber" é marcado como **opt-out** e não recebe mais campanha. O vendedor encerra educadamente e não insiste.
- A base usada no piloto tem declaração de consentimento do dono (14/08/2026) para contato comercial. Leads novos dependem da fonte (veja a [Segurança e LGPD](../empresa/seguranca-e-lgpd.md)).
