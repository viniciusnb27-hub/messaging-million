# Contrato tenant ↔ runtime do GestorFlow

Dona: frente gf-onboarding (trem `eva_trem_gf_20261103`). Consumidora: frente gf-runtime
(`apps/web/src/config/*`, `deploy/*`). Mudança no formato só com versão nova deste documento.

Migration: `supabase/migrations/20261106151000_gestor_platform_provisioning.sql`.
Testes: `supabase/tests/database/gestor_200..209_*.test.sql`.

## Resolver o tenant pelo host

```ts
const { data, error } = await supabase.schema("gestor").rpc("get_tenant_runtime", {
  p_host: window.location.host,
});
// data === null  -> host desconhecido ou cliente desligado: mostre a tela neutra, sem marca.
```

- Chamável por `anon` (antes do login), `authenticated` e `service_role`.
- `p_host` pode vir com porta, ponto final e maiúsculas: a função normaliza
  (`Gestao.Cliente.com.br:443.` → `gestao.cliente.com.br`).
- Busca em `gestor.tenant_domains` (`hostname` único → `tenant_id`). Domínio com
  `verification_status = 'DISABLED'` não resolve.

### Resposta (versão 1)

```json
{
  "tenant_slug": "celomar-patrimonio",
  "vertical": "patrimonio",
  "brand": {
    "name": "Celomar — Patrimônio e Recebíveis",
    "logo_url": null,
    "primary_color": "#101A2E",
    "secondary_color": "#3156D3"
  },
  "modules": ["assets", "billing", "contracts", "dashboard"],
  "support": { "email": null, "whatsapp": null }
}
```

| Campo                                          | Tipo                                             | Observação                                                                       |
| ---------------------------------------------- | ------------------------------------------------ | -------------------------------------------------------------------------------- |
| `tenant_slug`                                  | `string`                                         | `gestor.platform_tenants.slug`. Estável.                                         |
| `vertical`                                     | `"patrimonio" \| "luto" \| "juridico" \| string` | Derivado do template. Trate valor desconhecido como genérico.                    |
| `brand.name`                                   | `string`                                         | Nome do produto do cliente (`tenant_branding.product_name`).                     |
| `brand.logo_url`                               | `string \| null`                                 | Sempre `https://`.                                                               |
| `brand.primary_color`, `brand.secondary_color` | `string`                                         | `#RRGGBB`. Sempre preenchidos (há padrão).                                       |
| `modules`                                      | `string[]`                                       | Ordenado. Módulo ligado no gestor e não desligado no registro central (C-Level). |
| `support.email`, `support.whatsapp`            | `string \| null`                                 | WhatsApp só dígitos, com `+` opcional.                                           |

### Quando volta `null`

- host vazio, curto demais ou com mais de 253 caracteres;
- host sem linha em `gestor.tenant_domains` ou com domínio `DISABLED`;
- tenant fora de `ACTIVE`/`TRIAL`, organização não `ACTIVE`;
- organização sem instância no registro central, ou instância fechada: `enabled = false`,
  status fora de `pilot`/`active`, ou produto desligado em `private.eva_product_switches`.

Todo cliente novo nasce desligado, então o runtime recebe `null` até o dono ligar a
instância (assistente da plataforma ou C-Level) e o produto.

### O que nunca vem

Nenhum id interno, razão social, CNPJ, e-mail do dono, configuração de cobrança,
integração, domínio de outro tipo ou dado de cliente final. Campo novo só entra numa
versão nova deste contrato.

## RPCs da plataforma (assistente)

Só usuário logado com `gestor.platform_members` ativo em `PLATFORM_OWNER` ou
`PLATFORM_ADMIN`. `anon` e `service_role` recebem `42501` (`platform_admin_required`).
Cada ação grava `gestor.audit_logs` (`source = 'PLATFORM_ADMIN'`) e o histórico do registro
central quando muda a instância.

| RPC                                                                                       | Uso                                                                  |
| ----------------------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| `gestor.platform_vertical_templates()`                                                    | Templates (`patrimonio`, `luto`, `juridico`) com módulos permitidos. |
| `gestor.platform_provision_tenant(payload jsonb)`                                         | Cria o cliente desligado. Slug ou domínio já usado: `23505`.         |
| `gestor.platform_set_tenant_enabled(p_tenant_id, p_enabled, p_reason)`                    | Liga/desliga a instância no registro.                                |
| `gestor.platform_set_tenant_domain(p_tenant_id, p_hostname, p_kind, p_primary, p_remove)` | Inclui/remove domínio.                                               |
| `gestor.platform_resend_owner_invite(p_tenant_id, p_email?, p_expires_in_days?)`          | Reemite o convite OWNER (sem e-mail: usa o do último convite).       |
| `gestor.platform_list_tenants()`                                                          | Lista com estado ligado/aberto, domínios e último convite OWNER.     |

`p_tenant_id` é sempre `gestor.platform_tenants.id`.

### Payload de `platform_provision_tenant`

```json
{
  "vertical": "patrimonio",
  "slug": "acme",
  "displayName": "Acme Veículos",
  "reason": "Contrato assinado em 03/11",
  "legal": {
    "legalName": "ACME VEICULOS LTDA",
    "tradeName": "Acme",
    "taxId": "12.345.678/0001-90"
  },
  "brand": {
    "name": "Acme Gestão",
    "logoUrl": "https://...",
    "primaryColor": "#101A2E",
    "secondaryColor": "#3156D3"
  },
  "support": { "email": "suporte@acme.com.br", "whatsapp": "+5511999990000" },
  "modules": ["dashboard", "customers", "contracts", "billing"],
  "domains": [{ "hostname": "gestao.acme.com.br", "kind": "APP", "primary": true }],
  "owner": { "email": "dono@acme.com.br", "expiresInDays": 7 },
  "idempotencyKey": "opcional"
}
```

- `modules` omitido = todos do template; informado = precisa ser subconjunto dele.
- CNPJ/CPF fica só como hash + 4 últimos dígitos.
- O convite só grava `gestor.organization_invitations`; o vínculo nasce quando a pessoa
  confirma o e-mail no Auth. Nenhum e-mail é enviado por esta frente.
- Integrações nascem FAKE/SANDBOX desligadas, rotinas desligadas, segunda via pública desligada.

O seed fixo (`gestor_private.register_eva_client`, Celomar e Luto) usa o mesmo núcleo
(`gestor_private.platform_provision_core`) e continua idempotente.
