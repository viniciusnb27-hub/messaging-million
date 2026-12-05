---
id: EDEN-EVA-CANONICAL-EXECUTION-INDEX-20260817
status: CANONICAL_POINTER
owner: Eden / Terra
superseded_by: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
---

# EVA — ponteiro canônico de execução

A única autoridade humana ativa para a próxima implementação final da EVA é:

```text
docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md
```

A única autoridade máquina superior é:

```text
docs/eden/specs/eva-final-business-operating-system-20260818.yaml
```

O manifesto superior incorpora obrigatoriamente:

- execução detalhada;
- Sistema Operacional do Negócio;
- regras finais da Yatta/MobiMedical;
- telas funcionais;
- estratégia, projetos, aquisição e contratos;
- mapa de código;
- matriz de navegação;
- modelo financeiro;
- segurança e confiança;
- cache de produção e launch pack.

## Execução, qualidade e publicação

O Yatta Lab foi aposentado como módulo da EVA e não é mais pré-requisito de desenvolvimento ou publicação. A decisão e o escopo estão registrados em `docs/eden/EDEN-YATTA-LAB-RETIREMENT-20260923.md`. Documentos anteriores do Lab permanecem como histórico, não como autoridade operacional vigente.

Para mudanças de engenharia, usar o fluxo direto: branch isolada, revisão do diff, testes locais afetados, CI obrigatório do repositório, e validação ampliada conforme o risco. Mudanças de autenticação, autorização, tenant, banco, financeiro, Edge Functions ou infraestrutura exigem verificações de segurança e integração apropriadas.

Publicação requer SHA imutável validado, migrações compatíveis e forward-only, reconciliação de Functions/configuração remota, confirmação da versão em saúde e smoke autenticado da jornada alterada. CI verde, isoladamente, não prova comportamento autenticado nem autoriza pagamento, mensagem ou outra ação externa.

Runner canônico superior:

```bash
bash scripts/eden/eva-final-business-operating-system.sh check
```

O runner detalhado é chamado pelo superior e não deve ser usado como autoridade isolada:

```text
scripts/eden/eva-final-implementation-all-in.sh
```

Depois de capturar uma única vez o estado volátil de produção e reconciliar authorities/paths:

```bash
EVA_FINAL_PRODUCTION_CAPTURED=1 \
EVA_FINAL_AUTHORITIES_RECONCILED=1 \
bash scripts/eden/eva-final-business-operating-system.sh launch
```

## Ordem única de leitura

1. `AGENTS.md`;
2. `docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md`;
3. `docs/eden/specs/eva-final-business-operating-system-20260818.yaml`;
4. componentes obrigatórios apontados pelo manifesto superior;
5. cache de produção;
6. launch pack;
7. runner superior `check`;
8. fontes históricas/prebuilds somente quando apontadas pela lane.

Documentos anteriores de Final All-In, Super Implementação, SUB10, one-shot, batch, rehearsal, maturity, MCP/Notion, Cardápio, backlog e PR reconciliation permanecem como fontes de harvest/auditoria. Não são planos concorrentes.

## Regra operacional

```text
FREEZE CURRENT MAIN
→ CAPTURE VOLATILE PRODUCTION ONCE
→ RECONCILE REMOTE/GIT AUTHORITIES ONCE
→ DISTRIBUTE ONE SHARED FACT PACK
→ CONSUME CODE MAP + NAVIGATION MATRIX
→ HARVEST SELECTIVELY
→ IMPLEMENT ALL INTERNAL SOFTWARE AND RECOVERED BUSINESS CAPABILITIES
→ INTEGRATE
→ QA DOS CICLOS EMPRESARIAIS
→ FINAL SHA / READYZ / EVIDENCE
→ EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS
```

Não gastar tempo reaprendendo fatos estáveis. Nenhuma Luna repete inventário global sem finding contraditório concreto.

Não deixar Customer360, Event Ledger, Workflow Studio, Agent Factory, pós-venda, suporte, cobrança, Search/Action Center, estratégia/projetos, aquisição, contratos, fechamento financeiro, intercompany, Security Center ou telas funcionais para segunda rodada.

Não chamar o estado final de produção ou GO LIVE. Depois desta implementação, o backlog funcional interno conhecido deve ser zero; o restante só pode ser `EXTERNAL_GATE`, teste real ou decisão explícita de produto/segurança.
