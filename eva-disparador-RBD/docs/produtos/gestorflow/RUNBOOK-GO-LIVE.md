# GestorFlow — runbook de go-live de um cliente

Exemplo: Celomar (instância `celomar`, organização `celomar-patrimonio`). Para outro cliente,
troque os nomes. Cada passo tem uma caixa de evidência: preencha antes de seguir. Passos com
**[DONO]** só andam com o dono pedindo (regra de produção: nada de efeito externo sem pedido).

Estado de partida: cliente registrado e **fechado** pela migration
`20261023153000_gestor_clientes_celomar_luto.sql` (instância `pilot`, `enabled = false`, sem linha
em `private.eva_product_switches`, Asaas SANDBOX, rotinas desligadas, nenhum convite).

Antes de tudo: `DECISOES-DO-DONO.md` seções A, B e C respondidas e o drill de `BACKUP-RESTORE.md`
feito.

Nota: o front único por domínio (`gestor.get_tenant_runtime`, `deploy/web-gestor.Dockerfile`), o
onboarding (`gestor.platform_provision_tenant`), a importação genérica (`gestor-import`) e a
cobrança SaaS por cliente vêm de PRs deste trem. Onde o PR ainda não estiver na main, use o caminho
marcado "(legado)".

## 1. Pré-checagem do banco

```sql
select slug, enabled from private.eva_product_tenants where slug = 'celomar';
select count(*) from private.eva_product_switches;
select j.enabled, count(*) from gestor.scheduled_jobs j
  join gestor.organizations o on o.id = j.organization_id
  where o.slug = 'celomar-patrimonio' group by j.enabled;
```

- Evidência: [ ] instância `enabled = false`, rotinas todas `false`: **\_\_** (cole o resultado)

## 2. Dados do cliente

Grave razão social, CNPJ, suporte e marca (decisão A) por migration aditiva ou pela tela de
administração. Nunca por SQL solto em produção.

- Evidência: [ ] razão social e CNPJ gravados; PR ou commit: **\_\_**

## 3. Domínio e DNS

Registro A de `gestao.celomarautomoveis.com` e `celomarautomoveis.com` para a VPS
`75.119.151.19`; `www` como CNAME do principal.

- Evidência: [ ] `nslookup gestao.celomarautomoveis.com` devolve o IP da VPS: **\_\_**

## 4. Easypanel

No projeto do Easypanel, serviço tipo App, fonte GitHub `YattaTecnologiaTI/eva-disparador`, branch
`main`.

- Front do cliente: `deploy/web-gestor.Dockerfile` (resolve o cliente pelo domínio).
  (legado: `products/super-gestor/deploy/web-celomar.Dockerfile`, caminho de build
  `/products/super-gestor`.)
- Site público do Celomar: `products/super-gestor/deploy/site-celomar.Dockerfile`, porta 80.
- HTTPS ligado em todos os domínios. Build args só com valores públicos: `VITE_SUPABASE_URL`
  (`https://cuzhggjtfamlhdvbzafj.supabase.co`), `VITE_SUPABASE_ANON_KEY`, `VITE_APP_NAME`.
- As URLs do projeto `roubjeptwytkdxzgvbfh` em `30_CELOMAR_PENDENCIAS.md` não valem mais.
- Evidência: [ ] serviços criados; `https://gestao.celomarautomoveis.com/login` abre (data): **\_\_**

## 5. Supabase Auth

Painel → Authentication, projeto `cuzhggjtfamlhdvbzafj`:

- desligar "Allow new users to sign up"; manter "Confirm email";
- Site URL `https://gestao.celomarautomoveis.com/definir-senha`;
- Redirect URLs: acrescentar `https://gestao.celomarautomoveis.com/**`, sem remover as da EVA.

Atenção: Site URL e sign-up são globais do projeto. Confirme com o dono antes, porque afetam o
login da EVA.

- Evidência: [ ] sign-up off e redirects conferidos (print): **\_\_**

## 6. Secrets das Edge Functions

Criar em Edge Functions → Secrets, nunca no repo: `ASAAS_API_KEY` (sandbox agora),
`ASAAS_ENVIRONMENT=SANDBOX`, `ASAAS_WEBHOOK_TOKEN`, `DATA_ENCRYPTION_KEY`,
`PUBLIC_PAYMENT_SECURITY_PEPPER`, `INTERNAL_API_HMAC_SECRET`, `EVA_WEBHOOK_SECRET`. Lista completa
em `products/super-gestor/docs/29_FLOW_AMBIENTES.md`. Não use a conta Asaas de produção da
EVA/MobiMedical. Edge Function nova ou alterada vai pelo repo e workflow, nunca por upload manual.

- Evidência: [ ] `supabase secrets list` mostra os nomes (sem valores): **\_\_**

## 7. Ligar a instância e o produto **[DONO]**

Só com o dono pedindo: `enabled = true` em `private.eva_product_tenants` e linha em
`private.eva_product_switches` (comandos no PR da migration `20261023153000`).

- Evidência: [ ] autorização do dono (data e canal): **\_\_** ; `enabled = true` conferido: **\_\_**

## 8. Convite do OWNER

Pelo onboarding (`gestor.platform_provision_tenant`) ou, no legado, Authentication → Users →
Invite user com o e-mail do dono do cliente (decisão A). Ele cai em `/definir-senha`.

- Evidência: [ ] convite enviado a **\_\_** ; senha definida e login ok em: **\_\_**

## 9. Switches de integração

Ficam desligados até a decisão. Ligar um a um, com o dono pedindo: assinatura, WhatsApp, e-mail,
segunda via pública (`public_payment_portal`).

- Evidência: [ ] o que ficou ligado: **\_\_**

## 10. Rotinas **[DONO]**

Em `gestor.scheduled_jobs` do cliente, ligar uma rotina por vez (régua, locação semanal,
reservas). Confirmar a primeira execução nos logs antes da próxima.

- Evidência: [ ] rotina, horário e log da 1ª execução: **\_\_**

## 11. Asaas: sandbox → produção

1. Sandbox: cadastrar o webhook da função de webhook do Asaas (confira o nome real em
   `supabase functions list`) com o `ASAAS_WEBHOOK_TOKEN`; criar uma cobrança de teste e ver o
   webhook chegar.
2. **[DONO]** Com a conta Asaas de produção do cliente: trocar `ASAAS_API_KEY` e
   `ASAAS_ENVIRONMENT=PRODUCTION` e recadastrar o webhook na conta de produção.
3. Criar uma cobrança real de baixo valor e conferir a baixa.

- Evidência: [ ] webhook sandbox recebido: **\_\_** ; cobrança real baixada (id e data): **\_\_**

## 12. Importação de dados

Planilhas reais (decisão A) pela importação genérica (`gestor-import`); legado: `celomar-import`.
Rodar primeiro em prévia, conferir contagens, só então gravar.

- Evidência: [ ] linhas na planilha × linhas gravadas: **\_\_**

## 13. Smoke em produção

- [ ] `/login` abre com a marca do cliente
- [ ] o OWNER entra e vê só os dados do cliente
- [ ] cria cliente, contrato e cobrança de teste e cancela depois
- [ ] `/segunda-via` abre (só se autorizada)
- [ ] usuário de outro cliente não vê nada deste (isolamento)
- [ ] `/readyz` da EVA segue ok
- Evidência: **\_\_** (data, quem, prints)

## 14. Rollback

Produção é forward-fix: não volte para SHA antigo. Para recuar o cliente:

1. Fechar a instância: `enabled = false` em `private.eva_product_tenants` (o cliente fecha na hora).
2. Desligar as rotinas (`gestor.scheduled_jobs`) e os switches de integração.
3. Cobrança errada: `ASAAS_ENVIRONMENT=SANDBOX` e pausar o webhook no Asaas.
4. Dados: restaurar só como em `BACKUP-RESTORE.md`, em projeto à parte, nunca sobre a produção.
5. Corrigir com novo commit e novo SHA validado.

- Evidência (se usado): [ ] motivo, hora e quem fechou: **\_\_**

## Fechamento

Atualizar `docs/ESTADO-ATUAL.md` (cliente no ar, flags ligadas) e marcar as decisões feitas em
`DECISOES-DO-DONO.md`.
