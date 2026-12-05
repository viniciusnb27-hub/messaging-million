# Reconciliação de migrations (repo × produção)

[← Índice](README.md) · Relacionado: [Bancos de dados](bancos-de-dados.md) · [Tecnologia](tecnologia.md)

Para TI. Mostra o quanto o histórico de migrations do repositório (`supabase/migrations`) difere do histórico gravado na produção (`supabase_migrations.schema_migrations` do projeto `cuzhggjtfamlhdvbzafj`). Também diz o que já foi trazido para o repo e o que ainda falta.

Levantamento de 23/10/2026, só leitura (MCP do Supabase). Nada foi aplicado em banco. A regra do `AGENTS.md` continua valendo: **nunca rode `supabase db push` em produção antes de terminar a reconciliação**. As releases usam só o reconciliador `scripts/eden/run-pr156-reconciled-migration-release.sh`.

## 1. Números

|                                              | Versões |
| -------------------------------------------- | ------: |
| Gravadas em produção                         |     491 |
| Arquivos no repo (antes desta reconciliação) |     425 |
| Em comum                                     |     296 |
| **Só em produção**                           | **195** |
| **Só no repo**                               | **129** |

## 2. Só em produção (195)

| Grupo                              | Qtd | Situação                                                                                                                                                                                                                                                                                               |
| ---------------------------------- | --: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Era Lovable (14/06 a 08/07)        |  27 | O repo tem o **mesmo SQL** (md5 igual) com a versão deslocada em cerca de 3 segundos. Nenhuma ação.                                                                                                                                                                                                    |
| Voz (29/08 e 30/08)                |  13 | O reconciliador já trata como equivalentes (`REMOTE_EQUIVALENT_CANDIDATE_VERSIONS`). Nenhuma ação.                                                                                                                                                                                                     |
| Setembro                           |  14 | O reconciliador já trata como alias (evidências `PR156-SEPTEMBER*-REMOTE-ALIASES`). Nenhuma ação.                                                                                                                                                                                                      |
| Mesmo nome, outra versão           |  36 | O repo tem arquivo com o mesmo nome: **18 com SQL idêntico** e **18 com SQL diferente** (julho e 31/08). Os 18 diferentes podem explicar parte das diferenças de definição da seção 4.                                                                                                                 |
| Pós-baseline, já trazidas (23/10)  |   7 | `20260824114644`, `20260824131858`, `20260831080822`, `20260831081627`, `20260831081804`, `20260831084041`, `20261001030233`. Arquivo com a mesma versão e o mesmo SQL de produção, objetos conferidos com o catálogo; no pacote PR156 como já aplicadas.                                              |
| Pós-baseline, já iguais ao repo    |   5 | `20260826224638` (repete `20260826203553`) e `20260829185717`, `185745`, `185804`, `192321` (voz): as funções finais já são idênticas às do repo. Nenhum arquivo novo.                                                                                                                                 |
| **Antes da baseline, sem arquivo** |  90 | De `20260717165014` a `20260805002451`. Lotes em PR rascunho, fora do trem: lote 1 (17/07–20/07, #682, 15 arquivos), lote 2 (22/07–29/07, #683, 23), lote 3 (31/07–02/08, #685, 21); 8 versões só mexem em dados e ficam sem arquivo. **Lote 4 (03/08–05/08, 23 versões) não foi feito.** Ver seção 5. |
| Academy, aplicadas em 23/10        |   3 | `20261023100500`, `20261023100600`, `20261023100700`: gravadas em produção sem statements; reconstruídas do catálogo no #681 (mesclado).                                                                                                                                                               |

A baseline do pacote PR156 é `20260817144519`. Versões até ela não entram no pacote (o pacote recusa prefixo antes da baseline); entram só como arquivo de histórico.

## 3. Só no repo (129)

| Grupo                                   | Qtd | Situação                                                                                                                                           |
| --------------------------------------- | --: | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Par de uma versão de produção           |  90 | São os lados do repo dos grupos Lovable (27), voz (13), setembro (14) e mesmo nome (36) da seção 2.                                                |
| Distribuição de vendedores (14 e 15/08) |  20 | `20260814053000` a `20260815040000`. Nunca aplicadas em produção. **Arquivadas em 05/11/2026: os 20 arquivos saíram do repo** (decisão do dono).   |
| Financeiro v11 e aprovações             |   5 | `20260714093000`, `20260809193000`, `20260809201500`, `20260809213000`, `20260815235000`. Nunca aplicadas.                                         |
| Voz fake e flag do EVA Flow             |   2 | `20260815223000`, `20260821000000` (adiada no reconciliador).                                                                                      |
| Supervisor e controle de conversa       |   3 | `20260901025815`, `20260901180014`, `20260901192115`: o reconciliador as marca como "nunca aplicar" (`NEVER_APPLY_HISTORICAL_CANDIDATE_VERSIONS`). |
| Super-gestor CNPJ                       |   2 | `20261001000000`, `20261001025712`. Nunca aplicadas.                                                                                               |
| Registro de produtos e cobrança (21/10) |   5 | `20261021001000` a `20261021230000`. Pendentes de release.                                                                                         |

## 4. Catálogo: o que só existe em produção

Aplicando as migrations do repo do zero (PGlite, Postgres 17) e comparando com o catálogo de produção (schemas `public` e `private`; `academy` batia antes das 3 versões novas de 23/10):

| Tipo     | Só em produção | Só no repo |
| -------- | -------------: | ---------: |
| Funções  |            158 |         95 |
| Tabelas  |             53 |         27 |
| Views    |              3 |          0 |
| Triggers |             39 |         16 |
| Policies |            124 |         17 |
| Índices  |            170 |         80 |

Depois desta reconciliação caem 9 funções, 4 tabelas e 7 índices (pós-baseline). Quase tudo o que sobra vem das 90 versões antes da baseline. Os objetos "só no repo" são das migrations nunca aplicadas da seção 3.

Itens que **nenhuma migration de produção cita** e que, portanto, foram criados fora do histórico: as views `campaign_operational_alerts` e `campaign_operational_metrics`, a tabela `private.central_cpf_auth_links` e as funções `eva_resolve_cpf_auth_link` e `eva_upsert_cpf_auth_link`, `crm_my_companies`, `materialize_blast_campaign_queue(_from_cofre)`, `track_blast_contact_state`, `track_campaign_ai_outcome` e seus triggers, e as tabelas de cópia `private.eva_piloto_agente4_backup` e `private.production_remediation_snapshot_20260713`. Precisam de decisão (trazer para o repo ou remover de produção) antes de entrarem em qualquer arquivo.

## 5. Próximos passos

1. **Fixtures dos testes pgTAP.** Com o histórico de produção no replay, o `db-local` do lote 1 quebra 38 arquivos de teste. 34 caem em "Agent must belong to an active company membership": produção tem o trigger `crm_assign_agent_company` (`20260719022311`) e as fixtures criam agentes sem empresa ativa. Outros 4 caem em `digest(text, unknown) does not exist` (jornada de campanha de `20260719174750`, corrigida em produção por `20260729143006` no lote 2). O teste nativo do paciente quebra pelo mesmo trigger. Os testes foram escritos contra um banco mais frouxo que a produção: as fixtures precisam passar a criar a empresa e o vínculo do agente. Só depois os lotes podem sair do rascunho.
2. Fazer o lote 4 (`20260803033000` a `20260805002451`: efeitos externos, relatórios por empresa, gateway financeiro, aquecimento, handoff de agentes, Fruto), no mesmo método.
3. Decidir os itens criados fora do histórico (seção 4), mais `crm_leads.source_campaign_id` e `private.crm_company_hierarchy(uuid)`, que também não aparecem em nenhuma migration de produção.
4. Só depois: comparar as definições que existem dos dois lados e diferem e rodar o `db-local` com o histórico completo.
