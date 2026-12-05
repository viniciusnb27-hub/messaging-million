# Roteamento Astra / Terra / Luna

Solicitação do usuário: coordenar com Astra, acelerar frentes independentes com Terra/Luna e usar fast sem reduzir qualidade. Alteração aditiva em AGENTS.md; não altera o modelo de uma tarefa já iniciada nem configuração global.

## Roteamento verificado

- `gpt-6-astra`: coordenação, arquitetura e segurança; raciocínio alto nas decisões sensíveis.
- `gpt-5.6-terra` e `gpt-5.6-luna`: frentes limitadas, raciocínio low em checagens rotineiras.
- Quatro slots desta execução: integrador, Luna preflight, Terra testes, Astra revisão de segurança. As frentes não escrevem nos mesmos arquivos e não disparam CI por conta própria.
- Fast é tier de serviço, não sinônimo de raciocínio low. Os modelos anunciados pelo runtime suportam priority; AGENTS.md sozinho não ativa tier. Não foi editada configuração global nem prometido que o modelo do coordenador em execução foi trocado.

Fontes oficiais consultadas: [Astra](https://developers.openai.com/api/docs/models/gpt-6-astra), [catálogo de modelos](https://developers.openai.com/api/docs/models), [configuração Codex](https://learn.chatgpt.com/docs/config-file/config-reference). A distribuição de responsabilidades é uma decisão deste projeto, não uma garantia de desempenho do fornecedor.

## Reconciliação de autoridade

- Base Git: `95ec8196b90cd958ab5187d902a44fc29da97a5b`.
- AGENTS anterior: `dead20246587797a0bf98e7701ba7fc1e21ed69d7e7779c3bddfc1e464ed9266`.
- AGENTS atualizado: `b657ded38aa8137571c7526e0ad51fb251fca0649be81e47a3ca4aa07a72212d`.
- Capsules de correções anteriores preservam seus snapshots históricos; não devem ser reutilizadas como autoridade atual. A revisão adicional de reserva foi versionada em capsule v2 com o novo hash e referência à v1.
- Nenhuma regra de identidade, tenant, finanças, efeitos externos, proteção de segredo, migration forward, Lab ou CI foi removida. Selos históricos SOL não foram reescritos.

## Evidência e avanço

Luna repetiu 17/17 testes de manifesto e preflight (114 migrations / 29 funções). Terra repetiu 25/25 testes comportamentais em três arquivos e TypeScript workers. Astra revisou segurança e apontou uma lacuna de retomada: negação transitória de reserva marcada como error. O handler foi ajustado para pending com campanha pausada; não há envio automático, refund pós-provider ou alteração do SQL validado.

O percentual desta etapa usa quatro marcos explícitos, de mesmo peso operacional: (1) correções locais validadas; (2) roteamento documentado e revisado; (3) checkpoint remoto com CI iniciado; (4) CI completo aprovado. Não é percentual de funcionalidades nem de prontidão global. Produção ainda exige as provas de negócio, reconciliação e canário indicadas nos demais receipts.
