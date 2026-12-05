# Eva v2: arquitetura-alvo (desenho e padrão; nada é migrado agora)

Status: proposta de 25/10/2026. É só desenho. Nenhum deploy, migration ou mudança de infraestrutura sai deste documento.
Base: `docs/PADRAO-EVA.md` (regras de hoje), plano de AWS do dono (análise de 18/10: `ARQUITETURA-EVA-V2-AWS` e `PLANO-EVA-AWS-RESUMO`, nas notas da coordenação) e `docs/eden/specs/eva-modelo-integrado-20261026.md` (contrato de status e eventos).

## 0. Prioridades do dono (nesta ordem)

1. Terminar a Eva e começar a vender.
2. App iOS e Android.
3. Escalar os disparos.
4. Migrar parte da infraestrutura para a AWS.

Consequência: a v2 **não é um projeto à parte**. É o destino para onde as regras de hoje empurram o código, e cada passo tem de ser útil já (venda, app, disparo). Meta de dimensionamento: **60 mil clientes e prefeituras até o fim de 2026**.

## 1. Princípios

1. **Monólito modular, não microserviços.** Uma base de código, módulos com fronteira clara, dois processos (web e worker). Sem Kubernetes.
2. **Camadas com dependência para dentro:** telas e rotas → serviços de aplicação → domínio puro. Provedores e banco ficam nas bordas, atrás de adaptadores.
3. **Contratos tipados nas fronteiras** (Zod): tudo que entra (webhook, formulário, resposta de provedor, mensagem de fila) é validado antes de tocar no negócio; tudo que sai tem tipo versionado.
4. **Eventos são a espinha dorsal:** fatos de negócio vão para o `eva_event_ledger`; módulos reagem a eventos em vez de chamar uns aos outros.
5. **Nada preso ao Supabase onde não precisa.** O Supabase continua sendo o banco, o login e o RLS. Mas só a camada de dados fala com `supabase-js`; regra de negócio não sabe que ele existe.
6. **Idempotência e outbox** em toda integração externa: grava a intenção, executa, grava o resultado; chave única por evento externo.
7. **Dinheiro em centavos; "hoje" em `America/Sao_Paulo`.** Cálculo de dinheiro só no SQL (hoje) ou no domínio (v2), nunca na tela.
8. **Código em inglês; tela, log e texto em português do Brasil** (ver o padrão).

## 2. Camadas

```
 Telas v11 (React)        App móvel (iOS/Android)        Webhooks de provedores
        │                          │                              │
        └──────────────┬───────────┴──────────────┬───────────────┘
                       ▼                          ▼
              API (rotas finas: auth, validação, serialização)
                       │
              Serviços de aplicação  (casos de uso: "ativar paciente", "gerar PIX",
                       │              "conceder cortesia"; orquestram, abrem transação)
                       │
              Domínio puro            (regras, estados, cálculos; sem rede, sem banco,
                       │               testável com dados em memória)
          ┌────────────┼──────────────────────┐
          ▼            ▼                      ▼
   Portas de dados   Portas de provedores   Portas de eventos/filas
   (repositórios)    (Asaas, LSX, UAZAPI,   (publicar/consumir)
          │           Salvy, e-mail, LLM)           │
          ▼            ▼                      ▼
   Adaptador         Adaptadores            Adaptador
   Supabase/Postgres (um por provedor)      ledger + fila (pgmq hoje, SQS depois)
```

### Hoje no repositório → onde cabe

| Camada                | Hoje                                                                                               | Regra enquanto isso                                             |
| --------------------- | -------------------------------------------------------------------------------------------------- | --------------------------------------------------------------- |
| Telas                 | `src/pages/v11`, `src/components`                                                                  | Só apresentam; sem regra de negócio, sem cálculo de dinheiro    |
| Serviços de aplicação | RPCs `eva_<domínio>_<ação>` (o banco é a camada de aplicação hoje), `src/lib/eva/*-client.ts`      | Um caso de uso = uma RPC ou um cliente; nome por domínio        |
| Domínio               | SQL (status, comissão, plano) + `supabase/functions/_shared/*-policy.ts`, `src/lib/eva/*.ts` puros | Regra num lugar só; funções puras testadas sem banco            |
| Adaptadores           | `_shared/asaas-*.ts`, `_shared/clinic-*` (LSX), `uazapi`, `salvy`, e-mail                          | **Um adaptador por provedor** (seção 4); proibido chamar direto |
| Eventos               | `eva_event_ledger`, filas `pgmq`, `workers/eva-queue`                                              | Nomes canônicos (contrato integrado); payload sem dado pessoal  |

## 3. Domínios (módulos)

Cada módulo expõe um contrato (tipos + casos de uso + eventos) e esconde o resto. Dependem uns dos outros **só por eventos ou pelo contrato público**.

| Módulo        | Responsabilidade                                             | Fonte única                        |
| ------------- | ------------------------------------------------------------ | ---------------------------------- |
| `clients`     | Cliente (= `crm_leads.id`), identidade, dono, canal          | `eva_client_status` (status)       |
| `billing`     | Planos, cobrança, PIX, régua, inadimplência, conciliação     | Tabela de planos; Asaas = prova    |
| `clinic`      | Pronto atendimento, cortesia, degustação, vínculo com a LSX  | Estado financeiro do paciente      |
| `messaging`   | Conversas, funil SPIN, follow-up, opt-out, regras de destino | `eva_whatsapp_destination_allowed` |
| `dispatch`    | Campanhas, chips, roteador, aquecimento, janela de envio     | Pool de chips                      |
| `sales`       | Vendedor, revenda, franquia, comissão                        | Comissão só no SQL/domínio         |
| `acquisition` | Captação, anúncios, conversões, ROI                          | Canal/dono/UTM do lead             |
| `platform`    | Empresas, usuários, flags, saúde, auditoria                  | Flags `eva.<domínio>_<funcao>`     |

## 4. Adaptadores de provedores

Contrato mínimo de **todo** adaptador (um por provedor, num lugar só; a frente P5 detalha em `docs/arquitetura/adaptadores.md`):

- **Porta tipada** (interface do que a Eva precisa, não do que o provedor oferece): `AsaasPort.createCharge(input): Result<Charge, ProviderError>`.
- **Entrada e saída validadas com Zod**; payload do provedor entra como `unknown` e sai traduzido para tipos da Eva. Nenhum tipo do provedor vaza para o domínio.
- **Erros normalizados** (`ProviderError { code, retryable, providerStatus }`) e log em português natural com `code` estável.
- **Idempotência:** chave por operação; reenvio seguro.
- **Flag de efeito externo:** o adaptador respeita a flag (desligada = não envia, devolve resultado simulado explícito).
- **Fake para teste:** cada porta tem um fake em memória; o domínio e os serviços são testados sem rede e sem banco.
- Segredos só no adaptador (uma credencial por função/processo); nunca em log.

| Provedor | Porta (resumo)                                              | Observações                                                 |
| -------- | ----------------------------------------------------------- | ----------------------------------------------------------- |
| Asaas    | cobrança, PIX, assinatura, webhook, conciliação             | Gateway oficial; webhook com inbox idempotente              |
| LSX      | paciente, vínculo, pronto atendimento, status ativo/inativo | Mapeamento de status em `private.eva_client_status_lsx_map` |
| UAZAPI   | envio/recebimento de WhatsApp, estado do chip, QR           | Fica na infraestrutura própria (seção 6)                    |
| Salvy    | chips (linha/SMS/OTP)                                       | Idem                                                        |
| E-mail   | envio transacional e campanha                               | Atrás de flag                                               |
| LLM      | geração de resposta, medição de custo                       | Roteamento de modelo e orçamento por cliente no adaptador   |

## 5. Eventos como espinha dorsal

- Nomes canônicos (contrato integrado): `lead.created`, `trial.started`, `courtesy.granted`, `payment.received`, `payment.overdue`, `status.changed`, `consultation.used`, ...
- Envelope: `{ id, type, version, occurred_at, empresa_id, aggregate_type, aggregate_id, causation_id, actor, source, payload }`. Payload sem nome, CPF ou telefone em texto.
- **Hoje:** `eva_event_ledger` (Postgres) + `pgmq` + `workers/eva-queue`. **Na AWS:** o mesmo envelope em SQS (com DLQ) e EventBridge Scheduler para os crons. O consumidor não muda; só o transporte.
- Consumidores são idempotentes (chave = `event.id`). Reprocessar um evento nunca cobra nem envia duas vezes.
- `status.changed` só é gravado pela função única de status.

## 6. O que vai para a AWS e o que fica fora

**Regra do dono: o disparador de WhatsApp NÃO vai para a AWS.** IP de nuvem derruba tráfego e chips. Ele fica em infraestrutura própria (VPS).

| Peça                                                                               | Onde fica                                   | Por quê                                                         |
| ---------------------------------------------------------------------------------- | ------------------------------------------- | --------------------------------------------------------------- |
| Telas e API (CRM, portal do paciente, API do app móvel)                            | **AWS** (ECS Fargate, 2 zonas, `sa-east-1`) | Escala e disponibilidade; perto do banco                        |
| Worker de negócio (cobrança, Asaas, LSX, OTP por e-mail, jobs)                     | **AWS** (ECS Fargate)                       | Sem dependência de IP de chip                                   |
| Filas e agendador                                                                  | **AWS** (SQS + DLQ, EventBridge)            | Substituem `pgmq` e o scheduler da VPS por partes               |
| Banco, login, RLS, storage                                                         | **Supabase** (já em São Paulo)              | Continua; sobe de plano com a carga                             |
| Cofre (base de CNPJ, 65 GB)                                                        | **AWS** (RDS) + backup em S3                | Hoje sem cópia fora da VPS                                      |
| Segredos, logs, métricas                                                           | AWS (Secrets Manager, CloudWatch)           | Uma credencial por função                                       |
| **Disparador de WhatsApp, workers de envio, roteador de chips, UAZAPI, aquecedor** | **VPS própria (fora da AWS)**               | IP de nuvem derruba tráfego e chips; mantém reputação dos chips |

Fronteira entre os dois lados: **eventos e fila**, nunca banco compartilhado por consulta ad hoc. O lado AWS publica `dispatch.requested` / `message.send_requested`; o lado VPS consome, envia e devolve `message.sent` / `message.failed` / `chip.state_changed`. Se a AWS cair, o disparador segue com o que já tem na fila; se a VPS cair, a AWS acumula na fila.

Escala dos disparos (prioridade 3): mais chips e mais workers de envio **na VPS** (ou em mais VPSs), com o roteador de chips e a janela de envio no contrato `dispatch`; é independente da AWS e vem antes dela.

## 7. Dimensionamento (60 mil clientes e prefeituras)

Ordem de grandeza para planejar, a confirmar com medição de carga (`bun run eva:v11:loadtest`):

- **Banco:** Postgres do Supabase em Large/XL com PITR e réplica de leitura para BI. Índices de cobertura já feitos; consultas de painel por RPC leve ou visão materializada.
- **Web/API:** 2 a 4 tarefas pequenas atrás de um balanceador; estática em CDN. Sessão sem estado.
- **Worker:** escala pela profundidade da fila; teto de concorrência por provedor (limites do Asaas e da LSX).
- **Webhooks:** entrada rápida (valida, grava no inbox, responde 200) e processamento assíncrono. Pico de 60 mil cobranças no mesmo dia não pode depender de resposta síncrona do provedor.
- **Multi-tenant:** isolamento por empresa/franquia via RLS e GRANT (área sensível); prefeituras entram como empresas com política própria de dados (LGPD, retenção).
- **Custo:** o que manda é LLM + WhatsApp, não a infraestrutura; medir custo por cliente desde já (`eva.llm_*`).

## 8. Contratos para o app móvel (iOS e Android)

O app é um cliente a mais da mesma API: **nada de regra no app**. Dois perfis, mesma base. Desenho (a versão final nasce com o primeiro app):

- **Regras gerais:** API versionada (`/api/v1/...`), JSON, erros `{ code, message_pt }` (mensagem em português natural + código estável), paginação por cursor, idempotência por cabeçalho `Idempotency-Key` em escritas, login pelo Supabase Auth (JWT de curta duração + refresh) com PIN do paciente e MFA para equipe, `If-None-Match` para cache, sem dado de outro cliente (RLS). Push (FCM/APNs) por eventos, sem dado pessoal no texto da notificação. Tipos publicados num pacote compartilhado (`packages/contracts`, gerado por Zod/OpenAPI) usado pelo web e pelo app.
- **Paciente (portal):** perfil e plano (`GET /me`, `GET /plan`), titular e dependentes, histórico de cobranças e **Gerar PIX** (`POST /plan/charges`), upgrade e plano anual, **pronto atendimento em um toque** (`POST /clinic/emergency-session` → link de vídeo), consultas e receitas, preferências de contato e opt-out. Estado "cliente" vem de `eva_client_status`; o app só mostra.
- **Vendedor:** meu dia (`GET /seller/day`), carteira de leads com filtros padronizados (empresa/produto, período, canal, dono, status), conversa e **assumir/devolver para a IA**, envio de mensagem (passa pelo portão de destino), mudar etapa e valor da oportunidade, comissão prevista/realizada (somente leitura, calculada no servidor).
- **Fora do app, por enquanto:** Diretoria/financeiro completo (continua no web, celular via navegador responsivo).

## 9. Migração por partes (strangler)

Princípio: cada passo é pequeno, reversível por flag ou DNS e só acontece com a prioridade 1 a 3 em dia. Não virar o DNS em semana de campanha.

| Fase | O que acontece                                                                                                                                 | Pré-requisito                    | Volta atrás          |
| ---- | ---------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- | -------------------- |
| 0    | **Hoje, sem AWS:** padrão (este repo), adaptadores únicos, contratos Zod, regra fora das telas, eventos canônicos, backup do Cofre fora da VPS | Etapa 1 do padrão; frentes P1–P5 | n/a                  |
| 1    | Reconciliar banco e funções (prod × repo); PITR; extrair `packages/contracts`                                                                  | Reconciliação de migrations      | migrations aditivas  |
| 2    | API do app móvel (`/api/v1`) sobre os mesmos casos de uso; primeiro app (paciente)                                                             | Fase 0                           | versão da API        |
| 3    | Subir web/API e worker de negócio na AWS **ao lado** (mesmo Supabase, endereço paralelo)                                                       | Fase 1                           | apagar a pilha       |
| 4    | Virar o DNS (TTL 60 s); VPS segue 30 dias como reserva                                                                                         | Fase 3 validada                  | DNS de volta (5 min) |
| 5    | Estrangular o scheduler e as edge functions de negócio: crons → EventBridge, filas → SQS, função a função, cada uma com flag                   | Fase 4                           | flag por pedaço      |
| 6    | Cofre → RDS (cópia, validação, apontar)                                                                                                        | Backup feito na fase 0           | apontar de volta     |
| —    | **Disparador de WhatsApp permanece na VPS** (fila como fronteira); só escala em número de chips/workers                                        | —                                | —                    |

Ordem das edge functions a mover (da mais isolada para a mais crítica): conciliação Asaas, régua de cobrança, import LSX, follow-up, OTP, por fim `process-message` (conversa). Cada uma só sai quando tiver adaptador, contrato Zod e teste sem banco.

## 10. Regras de hoje que já empurram nessa direção

Todas estão em `docs/PADRAO-EVA.md`; resumo:

1. Regra de negócio fora das telas.
2. Um adaptador por provedor, com contrato tipado e fake.
3. Lógica pura testável sem banco (injetar cliente).
4. Eventos canônicos e consumidores idempotentes.
5. Dado de provedor entra como `unknown` + Zod; sem `any`.
6. Flags de efeito externo no banco, desligadas até o dono autorizar.
7. Dinheiro em centavos; data em `America/Sao_Paulo`.
8. Só a camada de dados fala com `supabase-js`.
9. Nada de workflow ou escopo de release novo por funcionalidade: migration aditiva + flag.

## 11. Fora de escopo agora

Migrar qualquer coisa, contratar AWS, criar o app, reescrever módulos. Este documento só orienta o que se escreve a partir de hoje.
