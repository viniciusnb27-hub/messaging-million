# 10. Qualidade e testes

[← Índice](README.md) · Anterior: [Infraestrutura e operação](09-infraestrutura-e-operacao.md) · Próximo: [Escalabilidade e capacidade](11-escalabilidade-e-capacidade.md)

> **Resumo.** Toda mudança passa por uma bateria automática antes de entrar: verificação de formatação e tipos,
> centenas de testes de unidade, testes dentro do próprio banco (que conferem, por exemplo, que um paciente não vê
> dados de outro), testes de ponta a ponta no navegador e conferência das funções de integração. Nada vai para
> produção sem essa bateria verde.

## 10.1 Estratégia (pirâmide de testes)

```mermaid
flowchart TB
  E2E["E2E no navegador (Playwright)<br/>jornadas completas, rede isolada"]
  DB["Testes de banco (pgTAP)<br/>RLS, funções, regras de negócio"]
  CT["Contratos e escopo de release (node --test)<br/>deno check das Edge Functions"]
  UN["Unidade e componentes (Vitest + jsdom)<br/>BFF, OTP, PIN, Asaas, LSX, telas"]
  E2E --- DB --- CT --- UN
```

| Camada                | Ferramenta                                                                | O que garante                                                                                                               | Onde                                                                                |
| --------------------- | ------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| Estática              | Prettier, ESLint, TypeScript (`tsc --noEmit`)                             | Formato, erros de tipo                                                                                                      | `package.json` (`format:check`, `lint`, `typecheck`)                                |
| Unidade e componentes | Vitest (node + jsdom), cobertura v8                                       | Lógica do BFF, criptografia, política de PIN, clientes Asaas/LSX, componentes do portal                                     | `tests/unit/`, `vitest.config.ts`                                                   |
| Edge Functions        | `deno check`                                                              | Compilação e tipos das funções                                                                                              | `ci.yml`                                                                            |
| Banco                 | pgTAP sobre todas as migrations em Postgres descartável                   | RLS, GRANTs, funções SECURITY DEFINER, máquinas de estado (cadastro, PIN, checkout, inbox Asaas, cancelamento, dependentes) | `supabase/tests/database/`                                                          |
| Seed de homologação   | Seed fictício aplicado 2× (idempotência)                                  | Banco sobe limpo e reaplicável                                                                                              | `scripts/homolog/`                                                                  |
| E2E                   | Playwright via `bun run test:e2e` (rede isolada com `unshare`/`iptables`) | Cadastro com OTP, jornadas de fechamento (degustação, estado `UNKNOWN`, autocadastro)                                       | `tests/e2e/patient-self-registration.spec.ts`, `tests/e2e/closure-journeys.spec.ts` |
| Release               | `node --test` dos escopos                                                 | Release só leva migrations/funções declaradas                                                                               | `ci.yml:258`, `scripts/eden/`                                                       |

## 10.2 Números (23/10/2026)

| Indicador                                 | Valor                                                                           |
| ----------------------------------------- | ------------------------------------------------------------------------------- |
| Arquivos pgTAP no repositório             | 259 (≈ 58 específicos de paciente, Asaas e clínica)                             |
| Última execução pgTAP completa registrada | 257 arquivos / **7.356 testes aprovados** (trem de release 2, 23/10/2026)       |
| Arquivos de teste Vitest                  | 577 (≈ 182 do portal, autenticação, Asaas, LSX e checkout)                      |
| Especificações E2E                        | 7 (2 do portal do paciente)                                                     |
| Versão em produção                        | `bde57ac2b013dda49a9d4ebbe59772f907c24556` — CI `ci.yml` **aprovado** nesse SHA |

Observação honesta: o commit mais recente de `main` em 23/10/2026 (`5a1a627d`) teve falha no job de checagem estática;
ele **não está em produção**. O avaliador deve conferir o CI do SHA indicado no [termo](16-termo-de-avaliacao-e-homologacao.md),
não do último commit.

Cobertura: gerada por `bun run test:coverage` (job `quality_coverage`, relatório lcov) sobre `src/lib/**` e
`supabase/functions/_shared/**`. **Não há meta mínima de cobertura imposta no CI**; o percentual do SHA avaliado deve
ser anexado como evidência.

## 10.3 Mapa ISO/IEC 25010

| Característica                        | Evidência                                                                                                                   |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| Adequação funcional                   | Fluxos do [cap. 4](04-fluxos.md) cobertos por pgTAP (máquinas de estado) e E2E                                              |
| Eficiência de desempenho              | Estudo de carga ([cap. 11](11-escalabilidade-e-capacidade.md)); auditoria de banco com `pg_stat_statements`                 |
| Compatibilidade                       | Integrações por contratos testados (Asaas, LSX, UAZAPI) com dublês; navegadores modernos de celular e computador            |
| Capacidade de interação (usabilidade) | Portal em português, fluxo curto, mensagens neutras; acessibilidade no [cap. 12](12-acessibilidade.md)                      |
| Confiabilidade                        | Idempotência, inbox/outbox, estados `UNKNOWN` com reconciliação; testes de concorrência (`scripts/test-eva-distribution-*`) |
| Segurança                             | [Cap. 7](07-seguranca.md); pgTAP de RLS e GRANT                                                                             |
| Manutenibilidade                      | TypeScript estrito, PRs pequenos, migrations versionadas, documentação no repositório                                       |
| Flexibilidade (portabilidade)         | Contêiner Docker único; host do portal configurável (`EVA_PATIENT_HOST`)                                                    |
| Proteção (_safety_)                   | Aviso de que telemedicina não substitui emergência; efeitos externos desligados por padrão                                  |

## 10.4 Ambiente de homologação e prova de conceito

- Banco de homologação com dados **fictícios** (`scripts/homolog/`, `docs/empresa/homologacao.md`); empresa MobiMedical
  com identificador fixo; nenhum dado real.
- Asaas em modo sandbox (`EVA_ASAAS_ENVIRONMENT=sandbox`) e LSX/WhatsApp com efeitos desligados ou números internos.
- Roteiro de PoC sugerido: o [termo, seção 16.4](16-termo-de-avaliacao-e-homologacao.md#164-verificações-práticas-sugeridas-sem-efeito-em-produção).
- Pendência conhecida: o host de homologação do portal depende de `EVA_PATIENT_HOST` configurado (`docs/empresa/homologacao.md` §7).

## 10.5 Evidências para anexar ao processo

| Evidência                                                | Como obter                                                                                              |
| -------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| Execução do CI no SHA avaliado                           | GitHub → Actions → `ci.yml` → filtro pelo commit; exportar o resumo                                     |
| Relatório pgTAP                                          | Log do job `quality_core_db`                                                                            |
| Relatório de cobertura                                   | Artefato do job `quality_coverage`                                                                      |
| Resultados E2E                                           | Log do job `quality_core_e2e`                                                                           |
| Bateria de testes funcionais por área e estudo de escala | `docs/qualidade/` (produzidos pelas sessões de teste e de escalabilidade; anexar a versão do mesmo SHA) |
| Supabase Advisors                                        | Painel Supabase → Advisors (segurança e desempenho), captura datada                                     |
