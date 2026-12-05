---
titulo: Operação e tecnologia
resumo: Arquitetura, como sai uma versão, homologação, segurança, chaves, escala até 60 mil clientes e quem faz o quê.
icone: cpu
---

# Operação e tecnologia

Este capítulo é para quem vai conversar com a TI (ou assumir a TI). A primeira metade é para qualquer pessoa.

## Arquitetura em uma imagem

```mermaid
flowchart TD
  U([Equipe e clientes]) --> T[VPS Contabo: Traefik + Caddy]
  T --> W[eva-web: CRM e portal]
  W --> DB[(Supabase São Paulo: banco, login, funções)]
  S[eva-scheduler: rotinas] --> EF[Edge Functions]
  Q[eva-queue: fila] --> DB
  EF --> DB
  Z([WhatsApp]) --> UZ[UAZAPI] --> EF
  EF --> LSX[LSX: clínica]
  EF --> AS[Asaas: cobrança]
  AS -- webhook --> EF
  EF --> IA[OpenAI / Gemini / DeepSeek]
```

- **O site** (CRM e portal do paciente) é um único aplicativo React + TanStack Start num container Docker na VPS da Contabo, atrás do Traefik e do Caddy.
- **Dados, login e a maior parte da lógica** ficam no Supabase, em São Paulo (projeto de produção `cuzhggjtfamlhdvbzafj`): Postgres com proteção por linha (RLS), Auth e cerca de 180 Edge Functions (30 delas do GestorFlow, `gestor-*`; contagem de pastas em `supabase/functions` em 04/11/2026).
- **A IA** usa OpenAI (gpt-4o-mini no agente de vendas), Gemini e DeepSeek. Os preços que ela fala vêm do banco, não do prompt.

## Os ambientes

| Ambiente        | Onde                                                                                                                  | Para quê                                                                                                                                |
| --------------- | --------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| **Produção**    | VPS + Supabase `cuzhggjtfamlhdvbzafj`                                                                                 | Clientes e equipe. Só muda por release com SHA validado.                                                                                |
| **Homologação** | Supabase `tvgxoxlpdpwxbndlncdy` ("EVA Homologação", em montagem; roteiro em [Homologação](../empresa/homologacao.md)) | Testar com **dados fictícios** (seed versionado, e-mails `@eva-homolog.test`). Asaas em sandbox, LSX desligada, WhatsApp sem chip real. |
| **CI**          | GitHub Actions                                                                                                        | Testes, tipos, migrations num banco descartável, pgTAP. Roda em todo PR.                                                                |

> [!ATENCAO]
> **CI verde não autoriza nada.** Ele prova que o código passa nos testes; não autoriza deploy, migration, secret ou ligar fornecedor. Isso é sempre decisão do dono, pedida no chat para aquele trem e aquela ação; nunca é autorização permanente.

## Como sai uma versão

```mermaid
flowchart TD
  A([Uma frente]) --> B[Uma branch; a coordenação junta num PR de trem]
  B --> C[CI verde do trem + revisão humana se área sensível]
  C --> D[Merge no main: SHA de 40 caracteres]
  D --> E[Workflow de deploy: Execução A, só prévia]
  E --> F{Prévia confere?}
  F -- não --> B
  F -- sim --> G[Execução B: aplica o escopo]
  G --> H[Container novo + /readyz]
  H --> I([X-EVA-Release = SHA])
```

1. **Uma frente = uma branch; um PR e um CI por trem.** Áreas sensíveis (login, portal do paciente, financeiro/Asaas, isolamento por empresa, deploy) pedem revisão humana.
2. O workflow **Deploy EVA production release** (`deploy-production.yml`) recebe o SHA e um **escopo** fechado (`edge_manifest`), que diz quais migrations e funções podem sair. Vários PRs juntos saem num **trem** (ex.: `eva_trem_2_20261023`).
3. Primeiro a **Execução A** (só prévia), depois a **Execução B** (aplica). O container anterior fica parado para emergência.
4. Conferência: `crm.yattatecnologia.com/readyz` com o cabeçalho `X-EVA-Release` igual ao SHA.

O roteiro completo (como o trem nasce, o que fica escrito no escopo, prévia, aplicação e o que conferir) está em [Release por trens](release-por-trens.md).

**Regras que não se negociam:**

- **Produção é só forward-fix**: deu errado, corrige com commit novo e publica um SHA novo. Nada de voltar para SHA antigo.
- **Migrations só aditivas ou compensatórias.** Produção e repositório têm históricos diferentes: **nunca** rodar `supabase db push` direto em produção.
- **Edge Functions** só pelo repositório + workflow. Nunca apagar uma função remota "inesperada": várias são webhooks chamados de fora.
- **Efeitos externos nascem desligados** (WhatsApp, e-mail, ERP, Salvy, cobrança, fila) e só ligam com pedido do dono.
- Credencial vazada: **remover e rotacionar**. Nunca esconder.

## Chaves de recurso (feature flags)

Cada empresa tem suas chaves. O padrão fica em `private.eva_feature_flag_defaults`; mudar por empresa é com `eva_admin_set_feature_flag` (exige motivo, fica auditado). A lista completa desde o Trem 47, com o estado de cada uma, está em [Chaves e estado dos trens](flags-e-estado-dos-trens.md). As primeiras que a diretoria conheceu:

| Chave                                  | O que faz                                                       | Padrão      |
| -------------------------------------- | --------------------------------------------------------------- | ----------- |
| `eva.executive_management`             | Abre a gestão do EVA Flow (e este manual)                       | por empresa |
| `eva.patient_plan_withdrawal_period`   | Arrependimento de 7 dias                                        | **ligada**  |
| `eva.contract_fine_collection_retries` | Remarcar a multa não paga até 3 vezes                           | desligada   |
| `eva.patient_plan_family_extra`        | Vender pessoa adicional no Familiar                             | desligada   |
| `eva.patient_plan_family_extra_lsx`    | Mandar a pessoa adicional para a LSX                            | desligada   |
| `eva.patient_plan_change`              | Troca de plano pelo paciente                                    | desligada   |
| `eva.patient_plan_dependent_remove`    | Paciente remover dependente                                     | desligada   |
| `eva.chips_*`                          | Grupo de chips, roteador, conversa por cliente, agente por tipo | desligadas  |
| `eva.voice_transcription`              | Transcrever áudio                                               | desligada   |

> [!ATENCAO]
> Nem toda trava é uma chave do banco. Algumas são **variáveis do servidor** (`EVA_PATIENT_MOBILE_AUTH_ENABLED`, `OUTBOUND_MESSAGES_ENABLED` no agendador) ou **secrets das Edge Functions** (`EVA_BILLING_DUNNING_*`, `EVA_ASAAS_RECONCILIATION_*`). A fila de disparos tem ainda a política `eva_whatsapp_global_dispatch_policy.enabled`, hoje `false`: nenhum envio proativo sai até o dono reativar.

## Segurança e LGPD em 6 linhas

- **Dados de saúde** ficam na LSX (prontuário) e no schema `private` da EVA; o navegador nunca acessa `private`.
- **Isolamento por empresa e franquia** é feito no banco (RLS), com testes automáticos.
- **Cartão** nunca passa pela EVA: vai direto ao Asaas.
- O **Encarregado de dados (DPO)** é o Ederson.
- Função nova no banco: `SECURITY INVOKER` por padrão; tabela nova: RLS ligada com política.
- Incidente de dados: siga [Segurança e LGPD, item 9](../empresa/seguranca-e-lgpd.md).

## Escalabilidade: até 60 mil clientes

O banco de produção é **pequeno e saudável** (cerca de 150 MB, 100% das leituras saem da memória). O gargalo não é o tamanho do banco: são os **fornecedores** e a **proteção**.

| Marco           | Máquina do Supabase | Custo Supabase/mês (estimado) | O que muda                                                                                 |
| --------------- | ------------------- | ----------------------------- | ------------------------------------------------------------------------------------------ |
| Hoje            | Micro (1 GB)        | ~US$ 25                       | Sem recuperação para um ponto no tempo (PITR): um erro grave pode custar até 24 h de dados |
| 1 mil clientes  | Small ou Medium     | ~US$ 130 a 175                | **Ligar PITR**                                                                             |
| 10 mil clientes | Medium (4 GB)       | ~US$ 180                      | Mais chips e ritmo por chip para campanhas e OTP                                           |
| 60 mil clientes | Large (8 GB)        | ~US$ 250 a 350                | Fila com lote para LSX e Asaas; réplica de leitura se o BI pesar                           |

Gargalos medidos: **LSX 25 vidas por minuto**, **campanhas 10 mensagens por minuto**, **Asaas 25 eventos por minuto**, **OTP 10 por minuto**. Detalhes: [Bancos de dados](../empresa/bancos-de-dados.md).

> [!PENDENTE]
> **Ligar o PITR** (recuperação para um ponto no tempo) assim que houver cliente pagando, e subir a máquina por marco. É um clique e custo no painel do Supabase.

> [!PENDENTE]
> **Desligar projetos Supabase sem uso** (FreeMobi, cópias de teste) e fechar os bancos da VPS que estavam abertos na internet com senha padrão em 16/10. Corrigir isso não custa nada e é o risco mais urgente do levantamento de bancos.

> [!PENDENTE]
> **Monitor externo do `/readyz`** a cada 5 minutos, avisando a TI. Hoje não existe alerta automático quando o site cai.

## Quem faz o quê (outubro/2026)

| Pessoa                                        | Papel                                                                      | Pode                                                                                                                               |
| --------------------------------------------- | -------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| **Ederson Junior**                            | CEO e Diretor de Produto, dono do EVA Flow, DPO                            | Tudo: GitHub, Supabase, VPS, painéis, deploy, ligar fornecedores                                                                   |
| **Daniel Elias**                              | Diretor Financeiro e Administrativo (`c_level` e `admin`)                  | Ler e decidir no EVA Flow; opera chips como o dono; acessos técnicos conforme receber                                              |
| **Michael Dias**                              | Diretor de Operações e Diretor de Marketing do Grupo (`c_level` e `admin`) | Ler e decidir no EVA Flow; opera chips como o dono; acessos técnicos conforme receber                                              |
| **Juliana**                                   | Franqueada (Franquia — Juliana)                                            | Minha Unidade: leads, equipe, comissão e financeiro só da unidade                                                                  |
| **Vendedores MEI** (Ingrid, Marcos, Angélica) | Vendedores da franquia                                                     | Meu Dia, Inbox, Minhas vendas, Academy                                                                                             |
| **Agentes de IA (Claude, Codex)**             | Escrevem código e documentação                                             | Subir a branch da frente (a coordenação abre o PR de trem). **Nunca** fazem deploy, migration ou ligam fornecedor sem o dono pedir |

> [!PENDENTE]
> **Antes de o dono se ausentar:** segundo owner no GitHub, no Supabase e na Contabo; segunda pessoa da diretoria na MobiMedical; senhas dos painéis num gerenciador compartilhado; a pessoa de TI com a própria chave SSH; cópia cifrada dos arquivos `.env` da VPS fora da VPS.

## Onde ficam os segredos (só os nomes)

| Lugar                                             | O que guarda                                         |
| ------------------------------------------------- | ---------------------------------------------------- |
| GitHub → Environments → production                | Acesso à VPS e token do Supabase para o deploy       |
| VPS `/opt/evadisparador/production/runtime.env`   | Chaves do Supabase e do portal do paciente           |
| VPS `/opt/evadisparador/production/scheduler.env` | As chaves do WhatsApp e do e-mail (`*_ENABLED`)      |
| Supabase → Edge Functions → Secrets               | Chaves de IA, UAZAPI, Salvy, LSX                     |
| Supabase → Vault                                  | Chave do Asaas e credenciais de dispositivos         |
| Gerenciador de senhas do dono                     | Painéis (Asaas, Salvy, UAZAPI, Contabo, LSX, GitHub) |
