# Ownership de dispatch e reconciliação

Base `95ec8196b90cd958ab5187d902a44fc29da97a5b`; capsule v2; execução local sem provider.

## Correção

`blast-contact.ts` condiciona cleanup e retry a status/claim/fila. O caminho pré-claim usa snapshot observado. Perda da reserva retorna ACK sem limpar a reserva sucessora nem agendar efeitos derivados da transição perdida. Confirmação seguida de erro de persistência também não enfileira reconciliação a partir de claim perdido.

`reconcile-delivery.ts` verifica lease e usa compare-and-set de status/claim/claimed_at/fila em confirmed, unknown e rejected proveniente de delivery_unknown. Lease ativa ou timestamp ausente/inválido não são sobrescritos. Snapshot rejected em processing não autoriza nova liberação nem efeitos derivados.

## Evidência

- `blast-claim-ownership.test.ts`: 8 casos comportamentais do handler real com DB stateful fake, incluindo takeover antes/depois de autorização, retry normal/terminal e fallback pós-provider.
- `reconcile-claim-ownership.test.ts`: 10 casos comportamentais, incluindo os três ramos de reconciliação e controles legítimos.
- Lane: 7 arquivos / 40 testes focados PASS; TypeScript workers PASS; Prettier PASS.
- Integração root final: 9 arquivos / 49 testes focados PASS; 17 testes do manifesto PASS; TypeScript workers PASS.
- Revisão read-only detectou e a lane corrigiu o fallback de reconciliação indireta. Root revisou os dois consumidores e seus derivados.

## Limites

Sem execução de provider ou dados reais. O tempo de lease segue o padrão existente de 10 minutos com Date.now(); não é prova contra clock skew em relação ao PostgreSQL. A revisão e os mocks não substituem certificação remota, aplicação reconciliada e canário. Nenhum achado global da plataforma foi fechado por este receipt.
