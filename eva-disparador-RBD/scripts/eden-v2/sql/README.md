# Scripts de dados do Éden v2

Scripts revisados para mudanças de **dados** (não de estrutura) em produção. Nenhum roda sozinho:
cada um precisa do OK explícito do Ederson e é executado uma vez, à mão, depois do deploy que ele cita.

| Script                                 | O quê                                                                                                                                  | Quando rodar                                                | Situação      |
| -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- | ------------- |
| `20261016-agentes-precos-prazo.sql`    | Preços das consultas (não assinante / assinante) e prazo de 10 min nos 2 agentes de clínica                                            | Depois do PR #434 publicado                                 | Não executado |
| `20261022-agente4-fidelidade-link.sql` | Agente 4: fidelidade de 12 meses + multa de 30% e regras comerciais no prompt; liga a config de clínica para o link assinado do portal | Depois do escopo `eva_venda_mobimedical_20261022` publicado | Não executado |
| `20261022-spin-receptivo-chip01.sql`   | Prompt novo do SPIN (regras comerciais de 22/10) e SPIN com status ativo                                                               | Antes de "Ativar atendimento" no chip01                     | Não executado |

## Registro de escrita já feita

- 16/10/2026: `agents.llm_model` de "Agente IA 2 - Vendas SPIN" e "Agente 4 - Outbound B2C MEI" mudou de `gpt-4o` para `gpt-4o-mini` (pacote A6, decisão D19).
  Só corrige o rótulo: o código já força `gpt-4o-mini` (`_shared/openai-economy.ts`). Para desfazer:
  `update public.agents set llm_model='gpt-4o' where name in ('Agente IA 2 - Vendas SPIN','Agente 4 - Outbound B2C MEI');`
