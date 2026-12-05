# MobiPedidos — checklist de go-live

Tudo aqui é efeito externo: só o dono executa ou autoriza, passo a passo
(AGENTS.md, "Regras de produção"). CI verde não autoriza nada. Produção é só
forward-fix.

Estado de partida (23/10/2026): o trem único levou para produção as migrations
`pedidos` (`20261023143000`–`143400`), o catálogo e o limite do Free
(`20261023152000`–`152200`) e a edge `pedidos-order-core`, que responde 503
sem a flag. O trem 2 também está aplicado: produção está em `20261023180000` (conferido por `list_migrations` em 23/10). O workflow `deploy-mobipedidos-web.yml` está no main (#700, trem 2).
O site não está no ar. Só existem dados de teste.

## 1. DNS

- [ ] Hostinger: registro `A` `pedidos` → `75.119.151.19` (VPS da EVA).
- [ ] Conferir: `nslookup pedidos.yattatecnologia.com` devolve o IP.

## 2. VPS

- [ ] `/opt/evadisparador/mobipedidos/production/build.env` com `chmod 600`,
      a partir de `deploy/env/mobipedidos-build.env.example`:
      `VITE_SUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co`,
      `VITE_SUPABASE_PUBLISHABLE_KEY=<publishable da EVA>`,
      `VITE_MOBIPEDIDOS_SALES_URL` (opcional). O build recusa o projeto antigo
      `dxjdkzkxogwycvsicigm`.
- [ ] Rota do Traefik: copiar `deploy/traefik-mobipedidos-production.yml` para
      `/etc/easypanel/traefik/config/mobipedidos-production.yml` (via
      `docker run --rm` com alpine `install`, como no PR #700).
- [ ] Certificado TLS emitido pelo Traefik depois do DNS propagar.

## 3. GitHub (repositório da EVA)

- [ ] Secret `MOBIPEDIDOS_SOURCE_READ_TOKEN` no environment `production`:
      token fine-grained, só `ederson-junior/pedidosfreemobi`, Contents e
      Checks de leitura.

## 4. Supabase da EVA (`cuzhggjtfamlhdvbzafj`)

- [ ] Auth → URL Configuration → Redirect URLs: `https://pedidos.yattatecnologia.com/**`.
- [ ] API → Exposed schemas: incluir `pedidos`.
- [ ] Secrets das edges:
  - `EVA_ALLOWED_ORIGINS` += `https://pedidos.yattatecnologia.com`
    (a tela de plano chama `eva-product-checkout` do navegador);
  - `PEDIDOS_APP_ORIGINS=https://pedidos.yattatecnologia.com`;
  - `EVA_PEDIDOS_ORDER_CORE_ENABLED=true` **só na etapa 7**.

## 5. Código

Ordem de merge (nenhum foi mesclado):

- [ ] pedidosfreemobi: #30 → #31 → #32 → #33 → #34 → #35. CI verde em cada um.
- [ ] EVA: base do MobiPedidos (`20261110170000` a `170500`), que traz o conteúdo do #715 com
      número novo. O #715 não entra.
- [ ] EVA, só para a venda paga: #706 (renumerar a migration para depois do
      último trem) → #716, status da assinatura (`20261023190000`, base #706).
- [ ] Release da EVA pelo `deploy-production.yml` com escopo próprio para as
      migrations acima e as edges `eva-product-checkout` e
      `asaas-payment-inbox-worker`: preview primeiro, apply depois, conferir
      `/readyz` e labels de release.

## 6. Site no ar (sem pedidos)

- [ ] `gh workflow run deploy-mobipedidos-web.yml -f source_sha=<SHA do main do pedidosfreemobi> -f confirmation=DEPLOY_MOBIPEDIDOS_WEB`
- [ ] `https://pedidos.yattatecnologia.com/readyz` responde e o header de
      release mostra o SHA publicado.
- [ ] Login com usuário da EVA e escolha de loja funcionam.

## 7. Pedidos online (loja piloto)

Roteiro completo em [runbook-loja-piloto.md](runbook-loja-piloto.md).

- [ ] Loja piloto provisionada pela EVA, cardápio publicado, horário e zona.
- [ ] Ligar `EVA_PEDIDOS_ORDER_CORE_ENABLED=true`.
- [ ] Pedido em modo de teste, depois pedido real: vitrine, checkout,
      fila, cozinha, entrega, acompanhamento.
- [ ] Log da edge: rate limit separa clientes por IP (não cai tudo em
      `checkout:unknown`).
- [ ] Limite do Free: pedido recusado antes de confirmar não conta.

## 8. Venda paga (Completo)

Depende da etapa 5 completa para o #706.

- [ ] Decidir o plano IA: voltar para `draft` até o módulo existir (recomendado).
- [ ] `update pedidos_private.runtime_flags set enabled = true, value = jsonb_build_object('sellerEmpresaId', '<empresa do Asaas>') where key = 'eva_paid_checkout';`
- [ ] `eva_products` MOBIPEDIDOS: `sales_enabled = true`, `billing_enabled = true` (decisão C-Level).
- [ ] `EVA_ASAAS_CHECKOUT_AUTHORIZATIONS` += `{"empresaId":"<empresa>","productCode":"MOBIPEDIDOS","enabled":true}`
      (`EVA_ASAAS_CHECKOUT_ENABLED=true` já é o da MobiMedical).
- [ ] `EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION={"empresaId":"<empresa>","productId":"<id MOBIPEDIDOS>","accountRef":"<accountRef da conexão>","enabled":true}`.
- [ ] Teste real com valor cheio: assinar o Completo em `/admin/plano`, pagar o
      PIX, ver o plano ligar (worker do inbox), cancelar e ver a assinatura
      cancelada no Asaas.

## 9. Sair da Vercel

- [ ] Desconectar o projeto do pedidosfreemobi na Vercel.
- [ ] PR removendo `vercel.json`.

## Desligar em caso de problema (forward-fix)

| Sintoma                 | Desliga                                                                                                    |
| ----------------------- | ---------------------------------------------------------------------------------------------------------- |
| Pedidos online com erro | `EVA_PEDIDOS_ORDER_CORE_ENABLED=false` (a vitrine responde 503)                                            |
| Cobrança errada         | `runtime_flags.eva_paid_checkout.enabled=false` e tirar MOBIPEDIDOS de `EVA_ASAAS_CHECKOUT_AUTHORIZATIONS` |
| Plano aplicado errado   | `EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION` com `enabled:false`; corrigir por commit novo                  |
| Site com defeito        | Publicar novo SHA corrigido pelo mesmo workflow (sem voltar SHA)                                           |
