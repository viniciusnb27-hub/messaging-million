# Academy — o que existe e como unificar com a EVA

Leitura de 23/10/2026 (produção só leitura, repositório e GitHub da org). Nada foi aplicado.

## 1. Hoje existem dois Academys

|                  | **Yatta Academy** (externo)                                                                                                                                                                                                                | **Academy nativa da EVA**                                                      |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------ |
| Banco            | schema `academy` no Supabase da EVA (migrado em 23/10; migrations `20261023100000`–`100700`)                                                                                                                                               | `public.eva_academy_*` e `private.eva_academy_*` (migrations de 18/08 a 15/10) |
| Tela             | Next.js em `academy.yattatecnologia.com` (mesma VPS da EVA, IP 75.119.151.19, rede `easypanel`)                                                                                                                                            | `/academy` e `/gestao/academy` (`AcademyNativeV11Page`, `AcademyAdminV11Page`) |
| Código           | repo `yattatecnologia/yattaacademy` (`main` com último commit de 11/07; branch `agent/eva-supabase-sso` com último commit de 01/08). O código está no GitHub; **falta provar que é igual ao que roda hoje** (jogo com NPC, trava de leads) | este repositório                                                               |
| Conteúdo em prod | 9 módulos (MobiMedical: produto, compliance, SPIN, objeções, fechamento…), 37 aulas, 40 questões, 9 simulações, 3 missões do jogo, 14 preços                                                                                               | **vazio**: 0 cursos, 0 aulas, 0 matrículas, 0 certificados                     |
| Pessoas          | 1 perfil (root_admin, ligado ao usuário da EVA, nível 0, não aprovado)                                                                                                                                                                     | ninguém                                                                        |
| Uso              | ativo hoje (geração de IA às 16:53 de 23/10)                                                                                                                                                                                               | sem uso                                                                        |

### Como cada um autentica

- **Yatta Academy → banco:** role própria `academy_app` (login com senha definida pela TI, `search_path = academy`).
  Não tem acesso a `public`. As 39 policies são `using (true)` para `academy_app`: o isolamento por vendedor e por empresa
  é feito **só pelo código** do Next.js, não pelo banco.
- **Yatta Academy → usuário:** dois caminhos no código.
  1. Login próprio via GestorUsuarios (`CENTRAL_AUTH_URL`); o Academy não guarda senha.
  2. SSO da EVA: `POST /auth/sso` com um `assertion` HS256 (`aud = "academy"`, segredo `EVA_SSO_SIGNING_SECRET`,
     branch `agent/eva-supabase-sso`). Está no ar: `POST /auth/sso` sem assertion responde 400.
- **EVA → Yatta Academy:** a edge `academy-sso-handoff` (no repo) pede ao GestorUsuarios um link `?sso_token=…`.
  Em prod existe também a `academy-sso` (versão antiga, só em prod; não apagar).
- **Identidade:** `academy.profiles.user_id` = `auth.users.id` da EVA. O trigger `link_eva_user` liga pelo
  `central_user_id` ou pelo e-mail (`academy.resolve_eva_user_id`).

## 2. O que funciona e o que não funciona

Funciona:

- Yatta Academy no ar, lendo e gravando no schema `academy` da EVA.
- Ligação do perfil do Academy ao usuário da EVA (o único perfil já está ligado).
- RPC `public.eva_academy_lead_release_status(empresa)`: a EVA consegue ler nota, nível, aprovação e motivo de bloqueio
  de cada vendedor (gestor vê todos, vendedor vê só a si).
- Trava de liberação de leads instalada e **desligada** (`academy.eva_lead_release_policies` vazia = modo `off` em todas as empresas).

Não funciona:

- **Botão "abrir Academy" na EVA:** nenhuma tela chama `academy-sso-handoff`. E, se chamasse, o link `GET ?sso_token`
  que ela devolve é recusado pelo Academy atual (`/login?sso=legacy_get_disabled`; o redirect ainda sai para
  `https://0.0.0.0:3000`, bug de proxy no Next.js). A EVA não assina o `assertion` que o Academy espera.
- **Trilhas por produto:** `academy.training_modules` não tem coluna de produto; todo o conteúdo é MobiMedical.
- **Progresso no EVA Flow (diretoria):** `/gestao/academy` mostra a Academy nativa (vazia), não o Yatta Academy.
- **Academy nativa:** sem conteúdo e sem uso; ainda dá capability via certificado (`private.eva_has_capability`).
- `docs/empresa` dizia "a Academy vale a interna". Com a migração de 23/10 isso deixou de ser verdade (ver seção 3).

## 3. Decisão do dono: o Academy é um produto dentro da EVA

Em 23/10 o dono decidiu: **"o Academy é um produto dentro da EVA"**. O Academy não é um sistema separado.

- **Produto `ACADEMY`** em `public.eva_products`: ativo, abre dentro da EVA (`/academy`). Venda, cobrança e
  comissão ficam desligadas até o dono ligar.
- **Página de produto** no EVA Flow, pelo kit de produto que já existe: `/produtos/academy`, no portfólio, nas abas
  de produto e no menu. Não é tela nova.
- **Telas v11 dentro da EVA:** `/academy` para o vendedor e `/gestao/academy` para a gestão e o EVA Flow. Sem
  cadastro separado.
- **Login único pelo auth da EVA.** Os vendedores são os perfis da EVA (`academy.profiles.user_id = auth.users.id`).
- **Base de dados:** fica o schema `academy`, porque tem o conteúdo, a nota, a aprovação, o jogo e a trava de leads.
  A Academy nativa (`public.eva_academy_*`) está vazia e fica congelada. Nada é apagado.
- **Primeiro uso:** treinar os vendedores da EVA.
- **Depois:** vender o Academy a outras empresas, por tenant (abaixo).

### Como fica pronto para vender por tenant

- **Tenant = empresa cliente** (`crm_empresas`). Cada cliente vira uma instância do produto `ACADEMY` no registro
  central (`private.eva_product_tenants`), com as capacidades `product.academy.manage|open|support` que o
  registro já cria.
- **Conteúdo:** `academy.training_modules.empresa_id`. Nulo = catálogo da Yatta, que todas as empresas veem;
  preenchido = conteúdo próprio daquele cliente, invisível para os outros.
- **Trilhas por produto:** `academy.training_modules.product_code` (código de `eva_products`, por exemplo
  `MOBIMEDICAL`). Nulo = trilha geral.
- **Equipe:** os membros ativos da empresa (`crm_empresa_members`). O gestor vê a equipe; o vendedor vê só a si
  (`public.eva_academy_team_progress`).
- **Certificação libera leads pela trava**, por empresa: `academy.sellers.approved` + política
  `off` → `shadow` → `enforce`. Só o dono liga, uma empresa por vez, sempre passando antes por `shadow`.

### Transição

As telas de aula, quiz, simulação e jogo ainda rodam no app Next.js `academy.yattatecnologia.com`. Até elas virem
telas v11, o botão "Abrir Academy" entra nele pelo login da EVA (assertion de 60 s, flag desligada). Depois o
app Next.js é aposentado, e o login próprio via GestorUsuarios sai antes disso.

## 4. Riscos

- **Trava de leads pode parar a distribuição.** Em `enforce`, todo vendedor não aprovado sai da escolha
  (round-robin, handoff de campanha e revenda) e o lead volta para a fila. Hoje só 1 perfil existe e não está aprovado.
  Além disso, `academy.sellers.daily_lead_limit` nasce **0**, e 0 bloqueia (`academy_daily_limit_reached`):
  ligar `enforce` agora pararia **todos** os leads da empresa. O padrão novo `require_approved = true` aperta mais.
  **Deixar desligado até o dono decidir.** Ordem segura: matricular, definir limite diário, `shadow` por alguns dias,
  ler `academy.eva_lead_release_decisions`, só então `enforce`.
- **Isolamento por empresa só no código do Academy.** As policies de `academy_app` são `using (true)`.
  Se o Next.js errar o filtro, um vendedor vê dado de outro. Revisão humana (área sensível: RLS/tenant).
- **Código do Academy sem prova de igualdade.** O código está no repo `yattaacademy`, mas ninguém comparou com o que
  roda em prod (jogo com NPC, trava, ligação com a EVA). Sem essa prova, não dá para corrigir ou republicar com segurança.
- **Duas edges de SSO** (`academy-sso` e `academy-sso-handoff`) e dois segredos (`CENTRAL_API_KEY`,
  `EVA_SSO_SIGNING_SECRET`). A antiga não deve ser apagada; fica sem chamador.
- **Segredo do SSO compartilhado** entre a edge e o Next.js: precisa de pelo menos 32 bytes e rotação combinada.

- **Isolamento por tenant ainda depende do app Next.js** enquanto ele existir: a role `academy_app` lê tudo.
  As telas v11 leem só por RPC com conferência de empresa.

## 5. PRs pequenos (nenhum aplicado, nenhum merge, nenhum deploy)

| PR   | O que                                                                                         | Teste                  |
| ---- | --------------------------------------------------------------------------------------------- | ---------------------- |
| #701 | Este documento                                                                                | docs                   |
| #707 | Produto `ACADEMY` em `eva_products` (migration `20261023170100`) + página `/produtos/academy` | pgTAP + vitest         |
| #702 | Conteúdo por empresa, trilha por produto e progresso da equipe (migration `20261023170000`)   | pgTAP                  |
| #703 | Ponte de login: edge `academy-sso-handoff` assina o login da EVA, desligada por flag          | vitest (contrato HMAC) |
| #704 | `/academy` e `/gestao/academy` com o progresso e o botão "Abrir Academy"; CSP `form-action`   | vitest                 |

Depois (próximos PRs):

- **Telas de aula e quiz em v11**, lendo e gravando no schema `academy` por RPC. São as mesmas `/academy` e
  `/gestao/academy`, sem tela nova.
- **Congelar a nativa:** tirar das telas o que usa `eva_academy_*`, só quando o dono confirmar.
- **Instância ACADEMY da Yatta** no registro central, quando o dono pedir.
- **Repo `yattaacademy`:** gravar `product_code`/`empresa_id`, filtrar por empresa e corrigir o redirect `0.0.0.0`.

## 6. Depende do dono

1. **Provar que o código do GitHub** (`yattatecnologia/yattaacademy`) **é igual ao que roda hoje**; se for diferente, subir o que roda.
2. **Conteúdo:** trilhas de MobiPedidos e FreeMobi (hoje só existe MobiMedical); quem aprova o conteúdo.
3. **Regras de liberação:** por empresa — `min_level`, `min_score`, `require_approved`, limite diário por vendedor,
   quem fica isento; quando sair de `off` para `shadow` e de `shadow` para `enforce`.
4. **Segredos:** criar `EVA_SSO_SIGNING_SECRET` (igual na edge e no Academy) e ligar `ACADEMY_SSO_ENABLED`.
5. **Publicação do front:** enquanto existir, o app Next.js fica na VPS da EVA (já está lá). Nada de Vercel. O
   destino são as telas v11 da própria EVA.
6. **Academy nativa:** confirmar que pode ser congelada (e, mais tarde, removida).
7. **Venda para outras empresas:** quando ligar a venda, a cobrança e a comissão do `ACADEMY`; preço e plano.
8. **Login via GestorUsuarios no Academy:** confirmar que pode ser desligado.
