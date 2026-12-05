# Gestão MobiPedidos na EVA — contrato da fase 1 (somente leitura)

Espaço próprio no menu da EVA, ao lado de CRM e Financeiro, para operar o
produto MobiPedidos (cardápio digital). Cliente, contrato, cobrança, nota e
comissão continuam no CRM/Financeiro; aqui só há atalho para lá.

Fase 1 não tem nenhuma ação que mude dado. Sem PII de cliente final
(nome, telefone, endereço de quem pede): só agregados. GMV do restaurante
não é receita da Yatta e a tela diz isso.

## Frentes e donos

| Frente      | Dono de                                                                                                                                                                                | Não toca                     |
| ----------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------- |
| DB          | `supabase/migrations/20261106154000`–`20261103809999`, `supabase/tests/**mobipedidos_backoffice*`                                                                                      | `src/`                       |
| Casca       | rota `/mobipedidos`, item de menu, `moduleKey`, `src/pages/v11/MobiPedidosGestao*`, `src/components/eva/mobipedidos-gestao/Shell*`, aba Visão geral, atalho em `/produtos/mobipedidos` | migrations, abas Lojas/Saúde |
| Lojas+Saúde | `src/components/eva/mobipedidos-gestao/{Stores,Store,Health}*`                                                                                                                         | migrations, rota/menu        |

Cliente tipado já pronto: `src/lib/eva/mobipedidos-backoffice.ts` (não mudar a
forma; mudança de contrato passa pela coordenação).

## Rotas

- `/mobipedidos` → Visão geral
- `/mobipedidos/lojas` → lista
- `/mobipedidos/lojas/:restaurantId` → detalhe
- `/mobipedidos/saude` → saúde da integração

`moduleKey`: `mobipedidos.gestao`. A casca expõe um componente de abas e
rotas filhas; a frente Lojas+Saúde exporta `StoresTab`, `StoreDetailPage` e
`HealthTab` (export default) que a casca importa por `lazy`.

## Acesso

Só equipe interna da EVA. A frente DB cria
`pedidos_private.mobipedidos_backoffice_can_read()` com o mecanismo de papel
interno já usado na EVA (documentar qual, no comentário da função). Sem acesso
→ `raise exception 'MP-BACKOFFICE-403'`. A tela mostra "Você não tem acesso à
gestão do MobiPedidos." e o item de menu some para quem não tem o módulo.

## RPCs (schema `public`, leem `pedidos`/`pedidos_private`)

Todas `security definer` com justificativa, `set search_path = ''`,
`revoke all ... from public`, `grant execute ... to authenticated`, `stable`.
Dinheiro em centavos (`bigint`). Datas ISO 8601. Campo sem fonte → `null`
(a tela mostra "sem dado"), nunca número inventado. `is_test` fica fora de
todas as contagens.

### `eva_mobipedidos_backoffice_overview()` → jsonb

```json
{
  "generated_at": "…",
  "stores": { "total": 0, "menu_published": 0, "accepting_orders": 0, "paused": 0, "idle_7d": 0 },
  "orders": { "today": 0, "month": 0 },
  "gmv_month_cents": 0,
  "plans": [{ "plan_code": "FREE", "stores": 0 }],
  "free_limit": { "near": 0, "over": 0, "threshold_pct": 80 }
}
```

### `eva_mobipedidos_backoffice_stores(p_search text default null, p_filter text default null, p_cursor text default null, p_limit int default 50)` → jsonb

`p_filter`: `null | 'paused' | 'idle_7d' | 'no_menu' | 'free_near' | 'free_over'`.

```json
{
  "items": [
    {
      "restaurant_id": "uuid",
      "name": "…",
      "slug": "…",
      "plan_code": "FREE|COMPLETO|IA|null",
      "orders_month": 0,
      "orders_limit": 50,
      "menu_version": 3,
      "menu_published_at": "…|null",
      "accepting_orders": true,
      "last_order_at": "…|null",
      "provision_status": "applied|pending|failed|null",
      "eva_customer_id": "uuid|null"
    }
  ],
  "next_cursor": "…|null"
}
```

Link público montado na tela: `https://pedidos.yattatecnologia.com/store/<slug>`.
Link do cliente: `/crm/clientes/<eva_customer_id>`.

### `eva_mobipedidos_backoffice_store(p_restaurant_id uuid)` → jsonb

```json
{
  "store": { "...mesmos campos de items[]": "", "created_at": "…" },
  "entitlement": { "plan_code": "…", "active": true, "limits": {}, "updated_at": "…" },
  "provisioning": [{ "at": "…", "status": "…", "detail": "…|null" }],
  "team": { "merchant_owner": 1, "merchant_admin": 0, "manager": 0, "staff": 0 },
  "hours": [{ "weekday": 1, "opens": "11:00", "closes": "23:00" }],
  "zones": [{ "name": "…", "fee_cents": 0, "min_order_cents": 0, "eta_minutes": 40 }],
  "billable_month": { "billable": 0, "reversed": 0 },
  "orders_by_day": [{ "day": "2026-11-01", "orders": 0, "gmv_cents": 0 }]
}
```

`orders_by_day`: últimos 30 dias. Restaurante inexistente → `MP-BACKOFFICE-404`.

### `eva_mobipedidos_backoffice_health()` → jsonb

```json
{
  "generated_at": "…",
  "billable_queue": { "pending": 0, "failed": 0, "oldest_pending_at": "…|null" },
  "provisioning": { "failed_24h": 0, "pending": 0 },
  "orders_24h": { "created": 0, "cancelled": 0 }
}
```

Janela: `billable_queue.failed` e `provisioning.pending` contam só os últimos 7 dias; `billable_queue.pending` não tem janela. O detalhe de provisionamento não devolve `last_error` cru: erro vira o código `falha_processamento`.

## Fase 2 (E3): Implantação, Pendências, Saúde por loja e canais

Continua só leitura. Migration `20261110190000` (faixa da E3). Mesmo gate (admin ou
c_level, `MP-BACKOFFICE-403`), sem PII de cliente final, sem segredo, sem payload e sem
erro cru: só códigos, contagens e datas. A aba Assinaturas é da E2 e não está aqui.

Abas: Visão geral, Implantação (`/mobipedidos/implantacao`), Lojas, Pendências
(`/mobipedidos/pendencias`), Saúde. A seção "Pix do consumidor" e "Entrega Freemobi" fica no
detalhe da loja (`StoreChannelsCard`), acima do cartão de gravação do gateway.

Defeitos corrigidos: o total de lojas não esconde mais a página inteira (com 0 lojas aparecem
os números e os primeiros passos); "Lojas" não diz mais "Sem testes" (loja de teste conta; só
pedido de teste fica fora); loja com menos de 7 dias não conta como parada (card e filtro
`idle_7d`); o plano só aparece com o entitlement ativo (suspensa → "sem dado");
"Pausadas" virou "Não aceitando pedidos", porque junta pausa do lojista, loja inativa e loja
ainda sem configuração.

### `eva_mobipedidos_backoffice_onboarding(p_limit int default 100)` → jsonb

`{ generated_at, total_steps: 7, summary: { stores, ready, provisioned, menu_published, hours,
zone, accepting, first_order, first_paid_order }, items: [{ restaurant_id, name, slug,
created_at, steps: { …7 booleanos }, done, total, ready, next_step }] }`. Itens do menos para
o mais avançado; `p_limit` de 1 a 200. "Loja pronta" = conta, cardápio, horário, zona e
aceitando pedidos (a regra mora só aqui). Primeiro login do lojista não entra: não há fonte.

### `eva_mobipedidos_backoffice_pendencies()` → jsonb

`{ generated_at, counts: { critical, warning, info }, items: [{ kind, severity, restaurant_id,
name, count, since }] }`, até 300, por gravidade e depois a mais antiga. `kind`:
`provisioning_failed`, `provisioning_pending`, `billable_failed`, `payment_review`,
`payment_dispute`, `refund_failed`, `delivery_needs_merchant`, `delivery_request_failed`,
`free_over`, `free_near`, `no_menu` (loja com mais de 3 dias sem cardápio). Resolver pela tela
é o trem seguinte.

### `eva_mobipedidos_backoffice_health_stores()` → jsonb

`{ generated_at, items: [{ restaurant_id, name, level, reasons[], last_order_at, orders_7d,
cancelled_7d, billable_failed, billable_pending, payment_review, delivery_failed_7d }] }`.
`level`: `critical` (conta falhou, medição com falha ou Pix em revisão), `attention` (qualquer
outro motivo: conta pendente, medição parada há mais de 1 h, despacho falho, 20% ou mais de
cancelados com 10 ou mais pedidos, sem pedido há 7 dias), `ok`, `no_data` (nunca teve pedido
e nada a apontar: nunca verde por ausência de dado).

### `eva_mobipedidos_backoffice_store_channels(p_restaurant_id uuid)` → jsonb

`{ payment: { flag_enabled, ready, configured, gateway, environment, pix_enabled,
account_status, api_key_set, webhook_token_set, charges_30d{status: n}, refunds_failed },
freemobi: { flag_enabled, configured, enabled, dispatch_mode, fallback_mode,
pickup_address_set, credentials_set, quotes_30d, dispatches_30d{state: n},
needs_merchant_action, last_dispatch_at, last_error_code } }`. Nunca devolve chave, token,
documento, conta do gateway, endereço de coleta, credencial, nome de segredo nem cliente.
Loja inexistente → `MP-BACKOFFICE-404`.

Fora desta fase: contato do lojista (sem fonte confirmada), primeiro login, SSO de suporte,
suspender/reativar loja, Ajustes e endpoint de saúde externo.

## Ações da Gestão (migration `20261110250000`)

Mesmo gate (admin ou c_level, `MP-BACKOFFICE-403`).

- `eva_mobipedidos_backoffice_failed_sales(p_limit int default 100)` → `{ generated_at, items: [{ sale_id,
store_name, plan_code, email_hint, error_code, attempts, failed_at, can_reprocess }] }`. Vendas `FAILED`, da
  mais antiga para a mais nova. O e-mail vem mascarado. `can_reprocess` repete só a trava do cancelamento; a do
  plano responde `product_sale_reprocess_closed` ao confirmar `eva_mobipedidos_sale_reprocess`.
- `eva_mobipedidos_backoffice_store_channel_connections(p_restaurant_id uuid)` → `{ generated_at, items: [{ id,
channel_code, status, external_merchant_id, updated_at }] }`. Sem `configuration` nem `last_error`.
- `eva_mobipedidos_backoffice_channel_approve(p_connection_id uuid, p_evidence text, p_external_merchant_id text)`
  → `{ id, status }`. Evidência de 5 a 200 caracteres (`MP-CHANNEL-400-EVIDENCE`). Só `pending_approval`
  (`MP-CHANNEL-404-CONNECTION`), só para `sandbox`. O merchant mandado tem de ser o da conexão
  (`MP-CHANNEL-409-MERCHANT_CHANGED`).

## Visual

Padrão v11 da EVA (`docs/PADRAO-EVA.md`): `PageHeader`, `GlassCard`,
`StatusBadge`, `EmptyState`, tokens do tema, sem cor solta. Números grandes
com rótulo curto, estados de carregando/erro/vazio sempre presentes, 375 px e
1440 px sem rolagem horizontal. Textos em pt-BR claro.

## Entrega

Cada frente: checagens da área (`bun run padrao`, typecheck, testes da área),
um push da própria branch no fim, sem PR. Relatório em até 5 linhas.
