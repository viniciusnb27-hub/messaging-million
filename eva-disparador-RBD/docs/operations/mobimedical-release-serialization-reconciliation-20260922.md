# Reconciliação da serialização de migration — 2026-09-22

## Falha comprovada

O PR #365 foi integrado em `2c325b1ef8bee74367331c2f816ab074cd7f9454`.
O Quality 35756181248 passou nesse SHA. O deploy 35758083076 parou antes
do dry-run/aplicação por `NO_GO_PR156_RECONCILE_REMOTE_ALIAS_FORWARD_REQUIRED:20260914190000`.
As quatro migrations de fechamento continuavam ausentes em produção após a falha.

O alias histórico exige o forward `20260919201434`. Consulta somente leitura
do catálogo remoto confirmou três statements: `begin`, corpo da função e `commit`.
O corpo foi comparado byte a byte com a fonte aprovada e é idêntico; não é uma
divergência da regra de pagamento. O CLI serializa o array com `;` e uma quebra
de linha, sem as duas linhas vazias externas da fonte.

- SHA-256 da fonte aprovada: `8f34639a1a524d7dd208cc123afc8769de5eaf83c9cd9dc0185eeca33ea08dbc`.
- SHA-256 da exportação de três statements: `e23e2e2ddb208ec5e6b57b9f0d8d814756b2b1536934c0f3c6677906f2cae7f7`.

## Correção delimitada

O reconciliador deriva uma representação adicional somente se os wrappers
da fonte forem exatamente `begin;\n\n` e `\n\ncommit;\n`. Remove apenas uma
linha vazia de cada wrapper; todos os bytes internos permanecem no hash.
A vinculação ao hash da fonte aprovada é preservada. Não há normalização
genérica de SQL, aceitação apenas por versão, alteração do ledger, replay,
`repair` ou `--include-all`.

A regressão fixa o hash observado, prova que o forward não volta a ser pendente
e rejeita tanto mudança de domínio de pagamento quanto whitespace interno.
Essa correção do publicador exige certificação e um novo deploy; não constitui
recibo de publicação nem comprovação de venda/atendimento.

O teste simulado do runner também foi alinhado ao contrato já vigente:
`DRY-RUN-VERIFIED.json` usa `pendingVersions`, e a confirmação pós-aplicação
exige a linha exata `Remote database is up to date.`. Não foi alterada a
validação de produção para acomodar o mock. O runner simulado passou, assim
como os dois testes focais de serialização e rejeição de drift.

## Alias de acesso identificado antes da nova publicação

O inventário remoto de 388 migrations contém
`20260921182517_eva_patient_whatsapp_login_and_holder_scope`, correspondente ao
candidato `20260921150852`. A comparação preservando literais encontrou 1.125
tokens em cada versão, sem diferença de SQL; apenas comentários e formatação.
Sem esse vínculo, o candidato histórico continuaria indevidamente pendente.

A evidência suplementar `PR156-SEPTEMBER21-REMOTE-ALIASES-20260922.json` preserva
as 13 linhas da auditoria anterior e fixa o único alias adicional com hashes
local/remoto, nome e versões exatos. Seu SHA de captura deve ser ancestral do
release. O runtime não normaliza tokens nem aceita equivalência por nome:
qualquer mudança de conteúdo exportado ou da fonte invalida o vínculo.

A certificação 35762268456 do candidato intermediário foi cancelada porque
a reconciliação ainda precisava desse alias. Não é um recibo de aprovação.
