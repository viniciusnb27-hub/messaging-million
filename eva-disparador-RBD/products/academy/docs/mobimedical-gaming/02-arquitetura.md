# Arquitetura

```text
Academy Shell
  -> sessão central, companhia MobiMedical, AppShell e design system
Gaming Feature
  -> access.ts: feature flag e autorização
  -> mission-schema.ts: contrato Zod e referências válidas
  -> mission-definition.ts: seed editorial oficial
  -> mission-engine.ts: transições puras, resposta livre, SPIN, compliance e score
  -> practice-content.ts: Plantão, Arena e Laboratório
  -> gaming-repository.ts: sessões, checkpoint, XP, competências, conquistas e analytics
  -> gaming-admin-repository.ts: draft, validação, publicação, arquivo e auditoria
  -> components/: UI responsiva, Modo Essencial e cena PlayCanvas client-only
  -> /api/gaming/: eventos autenticados, idempotentes e avaliados no servidor
```

O React recebe snapshots de missão já vinculados à versão persistida da sessão. Entidades PlayCanvas ficam isoladas em refs e não causam renderizações React a cada frame. Conteúdo publicado é imutável: alterações administrativas criam uma nova versão em rascunho.

O score de Gaming permanece separado do score que libera leads. Essa decisão impede que uma prática de jogo altere acesso comercial sem passar pelas regras oficiais da Academy.
