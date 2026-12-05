---
id: EDEN-CARDAPIO-SUBDOMAIN-SSO-PREBUILD-20260817
status: PREBUILT_FOR_NEXT_EVA_IMPLEMENTATION
owner: Eden / Terra
product: cardapio_digital
runtime_effects: NONE
authorizes_deploy: false
authorizes_provider: false
---

# Cardápio Digital — subdomínio, acesso pela EVA e pacote pré-construído

## 1. Decisão executiva

O Cardápio Digital permanece funcionalmente congelado até o fechamento da EVA e, depois, da MobiMedical. Porém, a próxima implementação da EVA deve nascer preparada para abri-lo como produto do ecossistema sem novo redesenho arquitetural.

O padrão de experiência será semelhante ao Academy: o usuário autenticado entra pela EVA, enxerga o produto somente se possuir autorização e, ao abrir, recebe um handoff server-side de curta duração para o subdomínio do produto. Não existe segundo login manual no fluxo normal.

## 2. Host canônico proposto

Host interno/produto:

```text
https://cardapio.yattatecnologia.com
```

Motivos:

- nome estável, independente do repositório `pedidosfreemobi`;
- não amarra a experiência pública à marca Freemobi;
- permite trocar infraestrutura sem trocar URL canônica;
- diferencia aplicação administrativa de lojas públicas/custom domains;
- encaixa no padrão `academy.yattatecnologia.com` já usado pela EVA.

Não usar como URL canônica:

```text
pedidosfreemobi.*
freemobi-cliente.*
<url de Vercel>
<host de Supabase>
```

Esses nomes podem existir como infraestrutura, mas nunca como identidade pública/canônica do produto.

## 3. Lojas públicas

O host `cardapio.yattatecnologia.com` é a aplicação administrativa/operacional do produto.

A experiência pública de restaurante deve continuar separada e aceitar, no futuro:

```text
https://loja.yattatecnologia.com/<slug>
https://pedido.yattatecnologia.com/<slug>
https://<dominio-do-restaurante>
```

A escolha final entre `loja` e `pedido` fica para a fase de produto do Cardápio. O domínio administrativo não deve ser usado como contrato de URL da loja pública.

## 4. Entrada dentro da EVA

A EVA deve possuir um registry único de produtos. O Cardápio entra nele como registro conhecido, mas `default_off`.

Contrato conceitual:

```ts
{
  id: "cardapio_digital",
  name: "Cardápio Digital",
  kind: "external_product_app",
  host: "https://cardapio.yattatecnologia.com",
  enabled: false,
  launchMode: "sso_handoff",
  requiredCapability: "products.cardapio.open",
  requiredProductAccess: true,
}
```

A navegação não deve hardcodar Cardápio em `AppSidebar.tsx`. Ela deve consumir o registry de produtos e renderizar somente os produtos autorizados.

### UX desejada

```text
EVA
  Produtos
    MobiMedical
    Cardápio Digital
    Freemobi
```

No primeiro corte:

- MobiMedical continua prioridade e pode permanecer como contexto padrão atual;
- Cardápio aparece somente para C-Level/admin/testers allowlisted;
- Freemobi aparece como produto conhecido, porém desabilitado se ainda não houver módulo operacional;
- vendedor só vê produtos explicitamente liberados.

## 5. Não criar segundo login

O usuário interno não deve digitar novamente e-mail/senha no Cardápio.

O fluxo alvo é:

```text
usuário autenticado EVA
  -> clica Cardápio Digital
  -> EVA valida sessão
  -> EVA valida membership ativa
  -> EVA valida capability
  -> EVA valida product_access
  -> EVA emite handoff de uso único
  -> redirect HTTPS para cardapio.yattatecnologia.com/auth/sso
  -> Cardápio consome token
  -> Cardápio cria sessão local vinculada ao eva_user_id
  -> token é invalidado
```

O padrão reaproveita a ideia atual de `academy-sso-handoff`, mas não deve copiar a dependência específica do Central/Academy.

## 6. Generalizar o Academy: Product Launch Broker

Em vez de criar uma nova Edge Function por produto, a próxima EVA deve preparar um broker genérico:

```text
product-sso-handoff
```

Input permitido:

```json
{
  "product_id": "cardapio_digital"
}
```

Nunca aceitar URL arbitrária enviada pelo browser.

Fluxo server-side:

1. `requireUser`;
2. resolve operação/empresa atual;
3. valida membership ativa;
4. resolve produto no registry server-side;
5. valida `products.<produto>.open`;
6. valida vínculo `user_product_access` vigente;
7. gera token opaco de uso único;
8. registra auditoria sem PII sensível;
9. retorna somente `targetUrl` pré-validada.

### Target URL

```text
https://cardapio.yattatecnologia.com/auth/sso?handoff=<opaque-token>
```

Regras:

- HTTPS obrigatório;
- hostname allowlisted no servidor;
- sem username/password em URL;
- sem redirect arbitrário;
- sem access token Supabase em query string;
- sem service role no browser;
- token opaco, single-use e TTL curto;
- `aud=cardapio_digital`;
- `iss=eva`;
- `jti` único;
- replay recusado.

TTL recomendado inicial: **60 segundos**, configurável server-side.

## 7. Sessão no Cardápio

O Cardápio hoje possui identidade e banco próprios. Na integração futura ele não deve se tornar autoridade da identidade corporativa.

Contrato recomendado:

```text
EVA/Supabase Auth = identidade canônica de usuário interno
Cardápio = sessão derivada/projeção operacional
```

O Cardápio mantém um vínculo estável:

```text
product_user_mapping
- id
- product_id
- eva_user_id
- product_user_id nullable
- tenant_id
- restaurant_id nullable
- status
- created_at
- updated_at
```

Não duplicar senha, CPF ou credenciais EVA no Cardápio.

## 8. Autorização multiproduto na EVA

Criar/normalizar contrato conceitual:

```text
user_product_access
- id
- empresa_id
- user_id
- product_id
- role_scope nullable
- status: active|suspended|revoked
- valid_from
- valid_until nullable
- granted_by
- created_at
- updated_at
```

Regras:

- membership de empresa continua obrigatória;
- `product_access` nunca substitui role/capability;
- vendedor MobiMedical não recebe Cardápio por herança;
- C-Level pode visualizar produtos conforme capability global/empresa, nunca por wildcard inseguro;
- revogação de produto bloqueia novo handoff imediatamente;
- sessão já emitida deve ter estratégia de expiração curta/revalidação para ações sensíveis.

## 9. Contexto de produto transversal

A próxima EVA deve criar um `ProductContext` canônico para UI e contratos internos:

```ts
type EvaProductContext = {
  productId: string;
  empresaId: string;
  legalEntityId?: string;
  businessUnitId?: string;
  tenantId?: string;
};
```

Esse contexto deve ser carregado explicitamente em CRM, Financeiro, Academy e dashboards quando a tela for product-scoped.

Não inferir produto apenas pela URL ou nome da empresa.

## 10. Rotas EVA propostas

Rotas canônicas internas, sem abrir o Cardápio real ainda:

```text
/produtos
/produtos/cardapio
/produtos/mobimedical
/produtos/freemobi
```

`/produtos/cardapio` inicialmente pode ser uma tela de prontidão somente leitura:

- produto;
- status: planejado / indisponível / homologação / ativo;
- entidade jurídica vigente;
- acesso do usuário;
- domínio canônico;
- integração financeira: preparada/não ativa;
- botão `Abrir Cardápio` somente quando o handoff estiver liberado.

Essa tela pertence à EVA. Ela não duplica o painel operacional do restaurante.

## 11. Financeiro: contrato já antecipado

O Cardápio nunca será um segundo financeiro corporativo.

### Fica no Cardápio

- order;
- payment projection do pedido;
- payment_status operacional;
- cashier_session;
- cashier_movements;
- delivery;
- canal/iFood;
- settlement operacional importado;
- indicadores da operação do restaurante.

### Autoridade EVA

- payment_intent;
- provider financeiro;
- webhook financeiro;
- idempotência financeira;
- ledger corporativo;
- contratos/assinaturas SaaS;
- recebíveis Yatta;
- comissões;
- payouts/repasses;
- DRE;
- CNPJ/legal entity;
- waterfall dos aportes/dívida inicial;
- consolidação por produto.

## 12. Contrato de pagamento pré-definido

Sem implementar provider agora, a EVA pode preparar o tipo:

```ts
type EvaPaymentIntent = {
  id: string;
  empresaId: string;
  productId: string;
  legalEntityId: string;
  tenantId?: string;
  restaurantId?: string;
  externalOrderId?: string;
  purpose:
    | "FOOD_ORDER"
    | "SAAS_SUBSCRIPTION"
    | "PLAN_UPGRADE"
    | "ADDON"
    | "MANUAL_INVOICE"
    | "OTHER";
  amountCents: number;
  currency: "BRL";
  status: "created" | "pending" | "paid" | "failed" | "cancelled" | "refunded";
  provider?: string;
  providerPaymentId?: string;
  idempotencyKey: string;
  correlationId: string;
  createdAt: string;
  paidAt?: string;
};
```

No primeiro ciclo, somente tipos, fake adapter, schema/contrato e testes. Nenhum Asaas real.

## 13. Eventos EVA <-> Cardápio já definidos

Envelope genérico:

```ts
type EvaProductEvent<T> = {
  eventId: string;
  eventType: string;
  version: 1;
  source: "eva" | "cardapio";
  productId: "cardapio_digital";
  correlationId: string;
  occurredAt: string;
  tenantId?: string;
  restaurantId?: string;
  payload: T;
};
```

Eventos reservados:

```text
cardapio.restaurant.created
cardapio.restaurant.activated
cardapio.order.created
cardapio.order.cancelled
cardapio.order.completed
cardapio.payment.requested
cardapio.refund.requested
cardapio.settlement.imported

eva.payment.created
eva.payment.confirmed
eva.payment.failed
eva.payment.refunded
eva.subscription.activated
eva.subscription.suspended
eva.subscription.cancelled
eva.entitlement.changed
```

Não conectar transporte/rede real agora. Criar apenas contratos e testes sintéticos.

## 14. Entidade jurídica

O produto Cardápio Digital deve possuir vínculo versionado com entidade jurídica, não CNPJ hardcoded em fluxo de produto.

Estado atual informado:

```text
product_id: cardapio_digital
legal_entity: RC
cnpj: 44.398.548/0001-07
status: current_operational_entity
```

O vínculo deve possuir vigência para permitir troca futura de CNPJ sem perder histórico.

## 15. Waterfall histórico

A obrigação econômica histórica permanece apenas no Financeiro EVA:

```text
Ederson: R$ 5.000 a recuperar
Daniel: R$ 5.000 a recuperar
Total: R$ 10.000
```

Lucro distribuível do Cardápio:

```text
1. quitar saldos de recuperação conforme regra vigente;
2. somente depois aplicar participação econômica vigente;
3. preservar snapshots históricos quando a participação mudar.
```

Não implementar essa regra no banco `pedidosfreemobi`.

## 16. O que pode ser implementado já na próxima EVA

### P0 — necessário agora

1. registry central de produtos;
2. IDs estáveis `mobimedical`, `cardapio_digital`, `freemobi`;
3. `product_id` nos novos contratos multiproduto;
4. `user_product_access` / equivalente;
5. `ProductContext` na UI/serviços;
6. relacionamento produto -> entidade jurídica com vigência;
7. tela `/produtos` e páginas de prontidão;
8. capability por produto;
9. broker genérico `product-sso-handoff` em modo fake/test-only ou estrutura sem deploy real;
10. tipos `EvaPaymentIntent` e `EvaProductEvent`;
11. testes cross-product e default-off;
12. telemetria/auditoria do handoff sem PII.

### P1 — pode ser pré-construído sem ativar

1. adapter de launch para Academy e Cardápio;
2. `ProductLaunchButton` genérico substituindo lógica especializada futura;
3. read model consolidado `product_readiness`;
4. projeção financeira por `product_id`;
5. Academy com trilhas relacionadas a `product_id`;
6. CRM opportunity com `product_id` obrigatório em novos fluxos;
7. fake PaymentIntent end-to-end;
8. fake ProductEvent bus local.

### ADIADO

- DNS real do Cardápio;
- deploy do `pedidosfreemobi` no novo host;
- integração Cardápio -> EVA em rede;
- Asaas real;
- checkout real;
- webhooks financeiros reais;
- split/payout real;
- migração de usuários do Cardápio;
- ativação para vendedores;
- mudança operacional do iFood;
- alteração funcional do repositório `pedidosfreemobi`.

## 17. Estrutura de componentes pronta para Codex

Sugestão de arquivos na EVA, sujeita a ajuste após inventário do código atual:

```text
src/config/products.ts
src/lib/products/contracts.ts
src/lib/products/registry.ts
src/lib/products/access.ts
src/lib/products/launch.ts
src/lib/products/payment-contracts.ts
src/lib/products/event-contracts.ts
src/contexts/ProductContext.tsx
src/pages/products/ProductsPage.tsx
src/pages/products/ProductReadinessPage.tsx
src/components/products/ProductLaunchButton.tsx
supabase/functions/product-sso-handoff/index.ts
supabase/tests/database/product_access.pgtap.sql
```

Não criar esses caminhos cegamente se já existir estrutura equivalente; primeiro reconciliar e reutilizar.

## 18. Testes mínimos já especificados

### Identidade/autorização

- usuário sem sessão -> 401;
- membership inativa -> 403;
- capability ausente -> 403;
- produto default-off -> 403/indisponível;
- vendedor MobiMedical sem Cardápio -> 403;
- C-Level allowlisted + produto teste -> target válido;
- target host divergente -> falha;
- token expirado -> falha;
- replay de token -> falha;
- token Cardápio usado no Academy -> falha de audience.

### Multiproduto

- lead MobiMedical não aparece no filtro Cardápio;
- lançamento financeiro MobiMedical não é atribuído ao Cardápio;
- acesso a produto não concede acesso a outro produto;
- entidade jurídica é resolvida pela vigência do produto;
- agregação consolidada = soma dos produtos autorizados sem duplicação.

### Pagamento fake

- mesma `idempotencyKey` não cria dois intents;
- `payment.confirmed` repetido não duplica ledger/projeção;
- `FOOD_ORDER` e `SAAS_SUBSCRIPTION` permanecem classificados separadamente;
- nenhum teste chama rede/provider real.

## 19. Prompt acelerado pronto para próxima execução

```text
Leia AGENTS.md e todos os documentos EDEN multiproduto de 2026-08-17, com prioridade para EDEN-CARDAPIO-SUBDOMAIN-SSO-PREBUILD-20260817.md. Implemente somente a fundação multiproduto da EVA. Não altere pedidosfreemobi, não ative Cardápio, não configure DNS, não chame Asaas e não mude SSO Supabase atual. Reconcile primeiro estruturas existentes e reutilize-as. Crie registry central de produtos, ProductContext, acesso user-product fail-closed, vínculo produto-entidade jurídica com vigência, páginas /produtos read-only, contratos PaymentIntent/Event e broker de product launch em modo test/fake. Preserve MobiMedical como produto operacional prioritário. Cardápio e Freemobi devem nascer default-off. Reutilize o padrão seguro do academy-sso-handoff apenas como referência: host server-side allowlisted, usuário autenticado, nenhum segredo no browser, nenhum redirect arbitrário. Execute testes cross-tenant, cross-product, replay, audience e idempotência. Resultado máximo: EVA_MULTIPRODUCT_FOUNDATION_READY.
```

## 20. Critério de conclusão desta antecipação

Esta especificação está pronta quando o Codex puder implementar sem precisar perguntar:

- qual é o subdomínio pretendido;
- como o produto aparece dentro da EVA;
- se existe segundo login;
- quem é autoridade de identidade;
- como produto se relaciona a usuário;
- como produto se relaciona a CNPJ;
- quem é autoridade financeira;
- qual é o contrato futuro de pagamentos;
- como eventos trafegam conceitualmente;
- o que pode ser feito agora;
- o que deve permanecer adiado.

Qualquer mudança futura deve ser forward-fix e documentada no Éden.
