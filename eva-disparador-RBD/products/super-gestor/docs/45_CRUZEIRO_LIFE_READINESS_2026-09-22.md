# Cruzeiro Life — estado consolidado de prontidão — 2026-09-22

**Escopo desta atualização:** checkpoint versionado do checkout anterior a este
documento (`c89f3d3`). Ela consolida apenas evidências locais e estáticas já
registradas. Não confirma VPS, DNS, TLS, EVA, Supabase remoto, providers,
carteira real, cobranças ou produção.

## Demo e piloto FAKE certificados

| Estado | Item                        | Evidência e limite                                                                                                                                                                                                                                              |
| ------ | --------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Verde  | Qualidade da aplicação      | `validation/final-cycle-verify-e2e-2026-09-22.json` registra `pnpm verify` aprovado, com formatação, lint, typecheck, 27 testes de web e builds dos workspaces. Os avisos de build ali listados permanecem conhecidos e não bloqueiam a execução local.         |
| Verde  | Jornada de apresentação     | O mesmo recibo registra 20 cenários Playwright aprovados: atalhos de demonstração, reset FAKE seguro, portal, cadastro manual, Customer 360, contratos, telemedicina, segunda via, guards e centros do Super Gestor. A execução é local e usa mocks.            |
| Verde  | Piloto isolado              | `validation/cruzeiro-life-current-sha-local-certification-20260922.md` registra build e inicialização local de `web` e `mock-api`, health pelo proxy interno e remoção da stack temporária ao fim. Não houve portas públicas nem uso de rede externa do piloto. |
| Verde  | Efeitos externos desligados | `validation/external-effects-static-audit-20260922.md` e `deploy/.env.pilot.example` mantêm Paglog, MobiMedical, assinatura e notificações em `fake`, com mocks no web e `PROVISION_DRY_RUN=true`.                                                              |
| Verde  | Separação de EVA            | `validation/design-check.json` preserva o snapshot de design para leitura; a aplicação Cruzeiro Life não exige alteração na EVA para a demonstração FAKE.                                                                                                       |

O candidato está pronto para **demonstração local ou piloto sintético isolado**.
Isso significa dados artificiais, mock API e providers em `fake`; não significa
produto persistente, homologação com cliente ou uso operacional real.

## Próximos passos locais seguros

Estes passos preservam a fronteira FAKE e podem ser retomados sem fornecedor,
EVA, VPS, provider ou dado real:

1. Definir e registrar o proprietário da linhagem de migrations e a decisão de
   reconciliação descrita em
   `validation/supabase-local-reconciliation-20260922.md`.
2. Somente depois dessa decisão, executar bootstrap local limpo em banco sem
   dados reais; gerar tipos, aplicar seed sintético e repetir os testes pgTAP,
   RLS positivo/negativo entre tenants e E2E.
3. Registrar a evidência do novo SHA: migrations aplicadas, tipos gerados,
   resultado de pgTAP/RLS, provisão sintética dos tenants e reexecução da
   certificação FAKE isolada.
4. Ensaiar backup e restauração **apenas** em ambiente temporário local depois
   de um bootstrap saudável, seguindo
   `validation/cruzeiro-life-backup-rollback-static-audit-20260922.md`.
5. Revisar a documentação de preparação do host sem publicar, seguindo
   `docs/42_CRUZEIRO_LIFE_VPS_PILOT_RUNBOOK.md`; qualquer subida, DNS ou TLS
   continua sendo um gate distinto com autorização e recibos próprios.

Não usar `migration repair`, `db reset`, `--include-all`, remoção de volume ou
replay de histórico como atalho. A falha ocorre no histórico e precisa de uma
decisão de linhagem antes de testar novamente.

## Bloqueios para uso real

| Estado    | Bloqueio                              | Por que impede uso real                                                                                                                                                                                                                                                                                    |
| --------- | ------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Bloqueado | Linhagem Supabase 005/025             | A migration `202609200025_universal_billing_core.sql` recria o trigger `billing_schedules_touch_updated_at`, já criado por `202609200005_operations_jobs.sql`. O bootstrap local para com `SQLSTATE 42710`; não existem tipos reais, seed completo, pgTAP nem prova dinâmica de RLS a partir desse estado. |
| Bloqueado | Persistência e isolamento comprovados | Ainda não há recibo de banco saudável, provisionamento persistente exclusivo do Cruzeiro Life, testes de negação de leitura/escrita entre dois tenants, backup cifrado e restauração temporária aprovada.                                                                                                  |
| Pendente  | Carteira existente                    | A carga real exige ambiente persistente certificado, amostra anonimizada, deduplicação contra banco, aprovação humana, apply idempotente e compensação por `import_id`, conforme `docs/41_CRUZEIRO_LIFE_HOMOLOGATION_READINESS.md`.                                                                        |
| Pendente  | Providers e comunicações              | Paglog, MobiMedical, assinatura, notificações e EVA permanecem sem adapter oficial homologado. São necessários contratos, sandbox, credenciais segregadas, testes contratuais e aceite de cada integração, como detalhado em `docs/44_CRUZEIRO_LIFE_MOCK_TO_OPERATIONAL.md`.                               |
| Pendente  | Publicação operacional                | Para qualquer host real faltam autorização explícita, configuração privada, saúde do container, rota crítica autenticada, DNS/TLS, observabilidade, rollback e evidência de ausência de impacto na EVA. Nenhum destes itens foi executado neste checkpoint.                                                |

## Decisão de prontidão

- **Pode avançar:** demonstração local e piloto sintético, com dados artificiais
  e todos os providers em `fake`.
- **Não pode avançar:** cadastro de clientes reais, importação de carteira,
  cobrança, pagamento, assinatura, telemedicina real, notificações, integração
  EVA, publicação operacional ou produção.
- **Gate técnico imediato:** decisão documentada sobre a migração 025 e novo
  bootstrap local saudável; os demais gates só passam a ser avaliáveis depois
  dessa prova.

As regras completas de evidência e de importação permanecem em
`docs/41_CRUZEIRO_LIFE_HOMOLOGATION_READINESS.md`. Este resumo não substitui
nenhum gate nem converte uma demonstração FAKE em autorização de produção.

## Atualização de 2026-10-18

**Base desta atualização:** commit `1ebbd91f`, a cabeça do PR #478 do EVA Flow
(branch `claude/flow-celomar-asaas`). Tudo o que está acima continua como
histórico de 22/09 e não foi apagado. O plano de lançamento, os bloqueios que
continuam valendo e as decisões do dono estão em
`docs/47_CRUZEIRO_LIFE_LANCAMENTO.md`.

| Estado             | Item                                      | O que mudou desde 22/09                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------------ | ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Resolvido          | Linhagem Supabase 005/025                 | O Flow corrigiu a `202609200025_universal_billing_core.sql` (commit `84429210`): o cronograma do motor universal passou a se chamar `billing_agreement_schedules`, com o gatilho `billing_agreement_schedules_touch_updated_at`. A tabela funerária `billing_schedules` e o gatilho `billing_schedules_touch_updated_at` continuam só na `202609200005_operations_jobs.sql`. Não renomear de volta: a `billing_schedules` é a mensalidade funerária. |
| Resolvido          | Banco sobe do zero (prova local)          | Em 17/10, as 77 migrations da base subiram do zero, sem erro, num Postgres local em WASM (PGlite, com simulação mínima de auth, storage e vault). Isso **não** substitui um Supabase de verdade: falta repetir no projeto de testes da Luto. O script `scripts/check-cruzeiro-life-readiness.mjs` agora confere essa linhagem nos arquivos.                                                                                                          |
| Resolvido          | Endurecimento do banco                    | `202610170005_base_hardening.sql` liga a proteção por empresa nas tabelas filhas (entre elas `household_members`), deixa a confirmação de pagamento só para o servidor (visitante não marca mais cobrança como paga), cria as funções públicas usadas pelos robôs e corrige o cálculo do resumo usado no cadastro de família. Completam a correção a `202610170022_server_pending_fixes.sql` e a `202610170090_pure_helpers_search_path.sql`.        |
| Resolvido          | Entrada na empresa (login)                | `202610170023_auth_membership_hardening.sql`: a pessoa só entra numa empresa por convite gravado pelo servidor (`public.organization_invitations` e `command_create_organization_invitation`) e não há mais papel ADMIN por padrão. O teste de banco `supabase/tests/database/023_auth_membership_hardening.test.sql` passou com 42 de 42 asserções no PGlite em 17/10. Faltam as telas de convite, criar senha e esqueci minha senha (frente L34).  |
| Disponível         | Asaas                                     | O Flow entregou a escolha do gateway por empresa (`202610170001_payment_gateway_settings.sql`), o cliente Asaas real (Pix, boleto, cancelamento), a baixa automática pelo aviso do Asaas e a segunda via refeita. Decisão do dono: a Luto usa Asaas com conta própria no CNPJ dela; Paglog só se o cliente exigir (`codex/DECISIONS_LOCKED.md`, item 8).                                                                                             |
| Continua bloqueado | Cobrança do plano fora do motor universal | A mensalidade e a adesão do plano ainda nascem em `invoices` pelo `command_create_billing` da `202609190009_application_commands.sql`, com o gateway `PAGLOG` gravado fixo (linha 284). O caminho do Asaas só enxerga parcelas de veículos e o motor universal, e nenhum código cria `billing_agreements` de origem `SUBSCRIPTION`. Um pagamento de mensalidade feito no Asaas não seria reconhecido. Frentes L15, L16 e L19.                        |
| Continua bloqueado | Persistência e isolamento comprovados     | A Luto ainda não tem banco. O dono decidiu por um projeto Supabase próprio (testes agora, produção depois); nada foi criado nesta fase. Falta também a permissão por papel nas tabelas (L18) e o teste de banco de que Luto e Celomar não se enxergam (L2).                                                                                                                                                                                          |

**Decisão de prontidão em 18/10:** continua valendo só a demonstração com dados
artificiais. O gate técnico imediato deixou de ser a migration 025. Agora é:
(1) o PR #478 entrar no branch publicado e passar no CI; (2) criar o projeto
Supabase de testes da Luto a partir dessa base, com a empresa de teste (L14);
(3) rodar ali os testes de banco e de isolamento. Os arquivos
`RELEASE_READINESS_LUTO_PILOT.json` e `RELEASE_READINESS_LUTO_PRODUCTION.json`
continuam com data de 20/09 de propósito: serão gerados de novo só depois do
banco certificado.
