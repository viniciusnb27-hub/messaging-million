---
titulo: GestorFlow, Celomar e Cruzeiro Life
resumo: O motor de gestão que atende vários clientes no mesmo banco da EVA, como um cliente novo nasce, o que continua desligado e o que falta o dono decidir.
icone: workflow
---

# GestorFlow, Celomar e Cruzeiro Life

O **GestorFlow** é o motor que a Yatta usa para **gerir clientes, contratos e cobranças de outras empresas**. Ele veio do antigo "Super Gestor" e agora mora dentro do banco da EVA, no schema `gestor`. Desde o trem de 03/11/2026 (`eva_trem_gf_20261103`) ele é **multi-cliente**: cada empresa atendida é uma organização isolada, criada por um assistente da plataforma, sem SQL feito à mão. Ele **não aparece como produto** no EVA Flow: aparecem os produtos que rodam em cima dele.

> [!ATENCAO]
> **Posição em 04/11/2026:** o trem multi-cliente está **preparado e sem deploy**. Celomar e Luto estão registrados e **desligados**. Nenhum cliente novo liga sem o "sim" do dono.

| Cliente do GestorFlow    | Empresa                                                                  | Vertical (modelo) | O que o GestorFlow faz lá                                                          | Na EVA                    |
| ------------------------ | ------------------------------------------------------------------------ | ----------------- | ---------------------------------------------------------------------------------- | ------------------------- |
| **Celomar**              | Celomar Automóveis (organização `celomar-patrimonio`)                    | `patrimonio`      | Veículos, contratos de financiamento e recebíveis                                  | Cliente piloto, desligado |
| **Luto Cruzeiro do Sul** | organização `luto-cruzeiro`                                              | `luto`            | Famílias, mensalidades e carência do plano funeral                                 | Produto **Cruzeiro Life** |
| Escritório do dono       | Escritório de advocacia (primeiro cliente previsto da vertical jurídica) | `juridico`        | Clientes, casos, documentos e honorários; processos e prazos ficam para outro trem | Primeiro lote, desligado  |

```mermaid
flowchart TD
  Y([EVA / Yatta]) --> G[GestorFlow: schema gestor]
  G --> C[Organização Celomar]
  G --> L[Organização Luto Cruzeiro]
  G --> N[Organização nova pelo assistente]
  L --> P([Produto Cruzeiro Life no EVA Flow])
  G --> R[Registro central da EVA: private.eva_product_*]
  R -- "desligado" --> C
  R -- "desligado" --> L
  R -- "desligado" --> N
```

## Como um cliente novo nasce

1. **Quem faz:** só um usuário logado que seja dono ou admin da plataforma (`PLATFORM_OWNER` ou `PLATFORM_ADMIN`). Chave de serviço e acesso anônimo são recusados de propósito.
2. **O assistente** chama `gestor.platform_provision_tenant`, escolhendo o modelo de vertical (`patrimonio`, `luto` ou `juridico`). Isso cria, de uma vez: a empresa na EVA, a organização no GestorFlow, a marca, os domínios, os módulos e o convite do responsável (`OWNER`).
3. **O registro central nasce DESLIGADO** (`enabled = false`, status `pilot`). Nada é enviado: o convite só grava a linha, sem e-mail nem WhatsApp.
4. **Ligar** é outro passo, só do dono: a instância (`private.eva_product_tenants`) e o produto (`private.eva_product_switches`). Desligar também é do dono e fecha o cliente na hora.
5. **Um site só para todos:** cada cliente usa o seu domínio; o mesmo site consulta `gestor.get_tenant_runtime(domínio)` e recebe marca, vertical, módulos e contato de suporte. Domínio desconhecido ou cliente desligado recebe "nada".
6. **Importar os dados do cliente** com o importador genérico (`gestor-import`), pelas planilhas no modelo do vertical. Celomar e Luto têm importadores próprios (`gestor-celomar-import`, `gestor-luto-import`).

O passo a passo completo de colocar um cliente no ar está em `docs/produtos/gestorflow/RUNBOOK-GO-LIVE.md` (14 etapas, com as marcadas **[DONO]**). O treino de restauração do banco está em `BACKUP-RESTORE.md`. As decisões abertas estão em `DECISOES-DO-DONO.md`.

## Isolamento: cada empresa é um mundo

- Cada cliente é uma **organização** separada. Uma não vê os dados da outra (há um teste automático de matriz de isolamento, `gestor_000_isolamento_matriz`).
- O schema `gestor` só é exposto na API quando o dono ligar; por padrão, nada fica público.
- A função de runtime `get_tenant_runtime` é a única parte aberta ao público, e devolve só marca, vertical, módulos e suporte.

## Cobrança: dois níveis diferentes

| Nível                               | Quem paga a quem                                       | Como                                                                                                                         |
| ----------------------------------- | ------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------- |
| **Cobrança do cliente final**       | Os clientes de uma organização pagam a ela             | Conta **Asaas da própria organização** (no Vault, `gestor_asaas_api_key:<org>`) ou modo MANUAL. Nunca a chave da MobiMedical |
| **Cobrança SaaS (Yatta → cliente)** | A organização paga a mensalidade do GestorFlow à Yatta | Fatura SaaS `gf-saas:` pelo **Asaas da conta Yatta**. A **Paglog foi trocada pelo Asaas, por organização**                   |

- A baixa da fatura SaaS volta pelo `asaas-webhook` da conta Yatta (função `gestor.saas_apply_payment_event`), por isso essa função entrou no escopo do trem. A conta Yatta precisa estar com o mesmo `accountRef` em `EVA_ASAAS_WEBHOOK_CONNECTIONS` e em `eva_billing_accounts.account_ref`.
- Duas chaves novas, ambas **desligadas**: `eva.gestor_saas_billing` (cobrança SaaS) e `eva.gestor_asaas_org_setup` (ligar o Asaas de cada organização).

## O que está desligado (de propósito)

| Trava                                  | O que segura                                                  | Estado             |
| -------------------------------------- | ------------------------------------------------------------- | ------------------ |
| `GESTOR_EDGE_FUNCTIONS_ENABLED`        | As funções `gestor-*` (são 30 hoje; respondem 503 desligadas) | desligada          |
| `GESTOR_PUBLIC_ONBOARDING_ENABLED`     | Cadastro público de novas empresas                            | desligada          |
| `SG_MESSAGES_OUTBOUND_ENABLED`         | Mensagens enviadas pelo GestorFlow                            | desligada          |
| `eva.gestor_saas_billing`              | Cobrança SaaS da Yatta                                        | desligada          |
| `eva.gestor_asaas_org_setup`           | Asaas por organização                                         | desligada          |
| Agendamentos (`gestor.scheduled_jobs`) | Faturas e cobranças automáticas                               | só se o dono ligar |
| Registro central                       | Celomar e Luto em "pilot", `enabled=false`                    | desligado          |
| Assinatura eletrônica                  | Fornecedor ainda não escolhido; roda em modo `FAKE`           | desligada          |

## Regras que o dono já decidiu (03/11/2026)

- **Taxas do Celomar:** juros do parcelamento 1,99% ao mês, multa por atraso 2%, mora 1% ao mês. As taxas valem **por cobrança**, e cada cliente novo tem as dele.
- **Segunda via pública** (cliente pega a segunda via do boleto sozinho): pode ligar, com código **só por WhatsApp**.
- **Cobrar o Celomar:** fica **grátis por enquanto**, sem data de início de cobrança.

> [!PENDENTE]
> **Ligar Celomar em produção.** Falta, por cliente: razão social, CNPJ, e-mails e telefones de suporte e de cobrança, endereço e WhatsApp, e-mail do dono do cliente (recebe o convite), domínio e acesso ao DNS, planilhas reais, conta Asaas de produção no CNPJ do cliente. Lista completa e marcada em `docs/produtos/gestorflow/DECISOES-DO-DONO.md`.

> [!PENDENTE]
> **Modelo comercial do GestorFlow como SaaS:** preço (mensalidade, setup, faixa por volume), conta Asaas de produção da Yatta para cobrar cada cliente, contrato único Yatta–cliente e quem assina pela Yatta, fornecedor de assinatura eletrônica, minutas jurídicas (compra e venda parcelada, locação para motorista de aplicativo) e termos de uso e privacidade do sistema de cada cliente. Sem decisão em 03/11/2026.

## Cruzeiro Life

A **Cruzeiro Life** é o plano de luto da Luto Cruzeiro do Sul: assistência funeral, translado, cremação, ossuário, sepultamento e telemedicina MobiMedical. Na EVA ela aparece em **Produtos → Cruzeiro Life**, com venda, cobrança e comissão **desligadas** e mensagens, cobrança e telemedicina também desligadas.

> [!PENDENTE]
> A Luto Cruzeiro do Sul ainda precisa responder as perguntas de negócio (carência de cada benefício, regras de dependentes, migração da carteira atual e outras). Sem as respostas P0, o sistema só roda com dados fictícios. Lista completa, por prioridade e com a sugestão segura de cada uma: [Cruzeiro Life: perguntas em aberto](../empresa/cruzeiro-life-pendencias.md).

> [!PENDENTE]
> **Preço, custo e comissão da Cruzeiro Life** (quem paga e quanto por pessoa, adesão, reajuste, multa, divisão do pagamento EVA × Luto). Ficaram fora do questionário a pedido do dono e seguem como `PENDENTE_CLIENTE`: a venda real fica bloqueada até serem respondidas.

## Na dúvida

- **"Carência"** na Luto é prazo até ter direito ao benefício. No Celomar, a mesma palavra quer dizer dias sem multa. Não misture.
- A regra segura enquanto não há resposta: **nunca cobrar, nunca mandar mensagem e nunca tirar direito do cliente** sem uma pessoa conferir.
- Documentos antigos do `products/super-gestor` (`RELEASE_READINESS_*.json`, `DELIVERY_STATUS.md`) são de 20/09 e **estão obsoletos**: não use como fonte de estado.
