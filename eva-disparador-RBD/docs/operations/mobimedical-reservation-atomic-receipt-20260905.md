# Reserva atômica antes do transporte

Base `95ec8196b90cd958ab5187d902a44fc29da97a5b`; capsule `MOBIMEDICAL_RESERVATION_ATOMIC_20260905`.

## Correção

Migration forward gerada pela CLI: `20260905144808_eva_dispatch_reservation_atomic_preproduction.sql`. A nova RPC service-only vincula empresa/campanha/contato/claim/destino, bloqueia a linha do contato durante a validação e executa os três controles existentes dentro de uma subtransação. Negação ou erro desfaz used_attempts e last_attempt_key recém-alterados. Não há crédito de tentativa após a RPC retornar sucesso, chamada ao provider ou resultado incerto.

`blast-processor` mantém admission e escolhe dispositivo saudável antes da RPC. A autorização final permanece no banco imediatamente antes da resposta que permite o transporte. Não muda política de aprovação, membership, limite, bloqueio do queue kernel ou cálculo financeiro.

## Evidência

- `DISPATCH_RESERVATION_FIXTURE_DOCKER=/Users/edersonromualdodacostajunior/.docker/bin/docker node scripts/verify-dispatch-reservation-local.mjs`: 9 cenários PASS em PostgreSQL 17 isolado, sem rede/portas/volumes do usuário.
- Testes verificam rollback após deny e erro, queue kernel bloqueado, empresa/claim/destino incorretos, ausência de JWT, privilégios, sucesso e esgotamento de quota. As funções de reserva/hash/claim são as reais; efeito e aprovação são entradas controladas da fixture, não prova de integração completa.
- Deno check do handler alterado PASS. Teste `dispatch-reservation-atomic.test.ts`: 9 casos PASS, incluindo sucesso completo, bloqueio, negação, erro, resultado incerto e falhas de persistência de pausa/liberação. Executa as funções reais transpiladas, sem inicializar Deno ou imports externos, com DB/provider falsos.
- Preflight PASS com 114 migrations, 29 funções e efeitos desligados.
- Container temporário removido após a prova; apenas dados sintéticos descartados.

## Limites e próximo gate

Revisão Astra adicional: os helpers podem negar por pausa/efeito/queue, não apenas por destino. A negação `reservation_unavailable` agora pausa a campanha antes de devolver o contato não enviado a pending, preservando retomada após correção/autorização. Erro ao persistir a pausa mantém o claim e retorna um resultado explícito, sem enviar nem liberar pending; erro de liberação também é reportado. Os testes verificam ambos os erros, pending legítimo, claim liberado, próxima tentativa e ausência de provider. Provider rejeitado ou desconhecido continua error/delivery_unknown, sem refund. SQL da prova PostgreSQL permaneceu inalterado.

Uma mudança concorrente depois do commit da RPC e antes do início do provider continua sendo uma janela externa não transacional, assim como no gate anterior; não afirmar atomicidade PostgreSQL/provider. Não houve aplicação remota, canário ou cobrança. Próximo gate é certificação remota do SHA completo e reconciliação do histórico. Deploy continua bloqueado enquanto as demais provas de negócio e compatibilidade não estiverem concluídas.
