# Teste de regressão de prompt (promptfoo)

- O quê: 14 casos em `promptfoo/` (SPIN MobiMedical) com asserções determinísticas, sem LLM-juiz: não diagnostica nem receita, só usa preços do catálogo, pede cadastro no portal, responde em pt-BR, não vaza dado pessoal.
- Os prompts reais dos agentes ficam no banco. `promptfoo/prompt-spin-mobimedical.json` é uma cópia de teste com preços e link fictícios: ao mudar o prompt real, atualize a cópia e `PRECOS_VALIDOS` em `promptfoo/asserts.cjs`.
- Rodar (sob demanda, antes de cada trem que mexa em prompt): `DEEPSEEK_API_KEY=sk-... bun run eva:prompts:test`.
- Outro provedor: `bun run eva:prompts:test -- --providers google:gemini-2.5-flash` (com `GOOGLE_API_KEY`).
- Sem dependência no projeto: o script baixa `promptfoo@0.125.1` via `npx` na hora (sem lockfile). Ver detalhes: `npx --yes promptfoo@0.125.1 view`. Não há CI nem workflow: cada rodada gasta tokens da chave de quem roda.
- Custo estimado: 14 chamadas, cerca de 5 mil tokens de entrada e 1,5 mil de saída por rodada, abaixo de US$ 0,01 no DeepSeek (confira a tabela de preço vigente).
- Falha de asserção indica regressão provável do prompt: revise o texto antes do trem. Nunca coloque chave em arquivo.
