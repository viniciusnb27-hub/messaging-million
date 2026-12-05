# EVA all-in — preparação local para migração

**Base da candidata:** `a47b4a21eb77025eb148abb603376964096a5ad1`

**Branch:** `codex/eva-all-in-main-20260830`
**Política:** nenhuma alteração de produção, VPS, Supabase remoto, provider,
campanha, pagamento, scheduler ou efeito externo nesta preparação.

## Estado observado antes da onda

- `origin/main` final reconciliada: `a47b4a21eb77025eb148abb603376964096a5ad1`;
- runtime web público observado: `350eee03e4231144a9540321b0d5279535f6038d`;
- `/readyz`: HTTP 200, `config=ok`, `supabase=ok`;
- PRs #300–#303 já incorporadas à `main`;
- Cardápio Digital permanece empacotado e default-off;
- Lead Vault, Intelligence Node e Infra/LLM são preparados apenas localmente.

## Pacotes locais desta onda

1. Lead Vault canônico em `/crm/lead-vault`, DEMO por padrão;
2. contrato e gateway Lead Data same-origin, default `OFF`;
3. API semântica privada do Intelligence Node, default `OFF` e fixture somente
   para smoke de contrato;
4. contrato PostgreSQL fail-closed, bloqueado até descoberta e mapeamento da
   cópia read-only;
5. contratos e tela DEMO de Infra/LLM, sem coleta ou SSH;
6. paridade visual dos tools read-only do Yatta Lab no catálogo MCP;
7. testes locais e Delta Pack antes de qualquer proposta de promoção.

## Fronteiras Supabase

- não criar uma segunda autoridade de segmentos;
- reutilizar `public.crm_campaign_segments`, que já possui RLS tenant-scoped;
- toda persistência futura exige empresa ativa, capability e payload versionado;
- `segment-service.ts` é somente contrato local e permanece desconectado da UI;
  antes de qualquer uso, a criação deve migrar para command/RPC server-side com
  capability Lead Vault própria (a policy genérica atual não é autorização suficiente);
- nenhuma migration histórica será alterada ou reaplicada;
- qualquer migration realmente necessária será aditiva, criada pela CLI depois
  da reconciliação do histórico remoto;
- migrations do Cardápio não serão agrupadas em um `db push` amplo;
- Functions remotas inesperadas nunca serão podadas por inventário local.

## Gates antes de migração

- [ ] candidata reconciliada com a `origin/main` final;
- [ ] testes focados, typecheck, build e Business OS aprovados;
- [ ] histórico remoto de migrations classificado;
- [ ] inventário remoto de Edge Functions e JWT classificado;
- [ ] pgTAP do escopo de banco aprovado em banco EVA isolado;
- [ ] adapter da cópia com role read-only, freshness e query plans revisados;
- [ ] transporte da UI autenticada para o gateway e unit/deployment privado do
      Lead Data API configurados; até lá, a tela permanece explicitamente DEMO;
- [ ] nenhum risco HIGH, CRITICAL ou UNKNOWN;
- [ ] mesmo SHA em PR, CI e artefato de release;
- [ ] autorização separada para migration/Functions/deploy;
- [ ] efeitos externos mantidos desligados após a publicação.

## Gates externos não antecipáveis em código

- credenciais e chaves gerenciadas;
- configuração WireGuard e firewall dos dois VPS;
- ativação de collectors e modelos;
- aplicação remota de migrations e Functions;
- smoke autenticado com empresa aprovada;
- qualquer campanha, envio, provider, billing ou pagamento.
