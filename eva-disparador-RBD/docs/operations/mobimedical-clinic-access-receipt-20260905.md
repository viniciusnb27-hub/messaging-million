# MobiMedical — política de acesso e regressão pré-deploy

## Estado

`LOCAL_POLICY_TESTED_NOT_RUNTIME_WIRED` — não é aprovação de deploy nem de atendimento real.

Base preservada: `01ae3a139267583c946f3f483a9ac404a81bf50c`.
Cápsula: `mobimedical-clinic-access-capsule-20260905.json`.
Hash: `2007d87edbbcc0e35de605033d5fa5d25f8b7ce97ebaeb437f1b519cb66e9164`.
Algoritmo: SHA-256 do JSON com chaves recursivamente ordenadas, excluindo `capsule_hash`.

## Ownership e alterações

- Terra: `clinic-access-policy.ts` e seu teste. Política pura exige escopo canônico coincidente para sessão, pagamento e benefício. Sessão ACTIVE pode ser reutilizada; teste UNUSED exige reserva atômica; RESERVED fica pendente; após CONSUMED, só RECEIVED com benefício vigente e quota permite solicitar reserva paga. CONFIRMED não libera. Reversões não restauram a gratuidade.
- Luna: testes HTTP de `eva-clinic-catalog` usando entrypoint e handler reais, com dependências externas simuladas.
- Root: revisão da política; correção de testes de agente que inicialmente paravam na configuração antes de atingir o lookup; sete novos casos no handler de agendamento para médico indisponível/ambíguo, classificação real/genérica e falha transitória antes do claim.
- Trabalho anterior preservado; nenhum commit, push, migration remota, segredo ou provider alterado nesta rodada.

## Evidências locais

- Suíte anterior ao novo delta: 268 arquivos / 1.279 testes aprovados.
- Suíte integrada após a implementação: 270 arquivos / 1.300 testes aprovados. Depois da limpeza de tipos no teste HTTP, seus 9 casos foram reexecutados e aprovados, assim como TypeScript. ESLint desse arquivo terminou sem erros nem avisos.
- Handler de agendamento após novo delta: 22 testes aprovados.
- TypeScript e build Vite aprovados; build com aviso de importação estática/dinâmica de ExecutiveCockpitV11Page, sem falha.
- Preflight do pacote: 116 migrations e 30 Functions, inventário/configuração correspondentes. Isso não comprova aplicação remota.
- PostgreSQL 15 isolado: `verify-clinic-claim-local.mjs` aprovado. Verificou exclusão de dois claims concorrentes, ownership da tentativa, recibo/idempotência, estados UNKNOWN/terminais, ACL e ausência de eventos duplicados. Trata-se do claim de agendamento existente, NÃO da futura reserva de gratuidade.
- Contêiner `eva-clinic-claim-20260904` criado sem rede, portas ou bind mounts e encerrado após o teste; somente fixture sintética descartada. Bancos existentes não utilizados.

## Bloqueios reais de entrega completa

1. O helper de política ainda não é chamado pelo runtime: faltam reserva transacional da gratuidade/quota e registro reconciliado de sessão PA.
2. O agendamento ainda recebe `patient_cpf` do caller. Autorização de request não prova vínculo entre esse documento e o beneficiário. Implementar resolução de identidade no servidor e provisionamento LSX idempotente antes de habilitar efeitos.
3. As tabelas de CPF ligadas a Auth não provam por si só a identidade de dependentes CRM. Não reutilizar CPF do titular por inferência.
4. Falta a cadeia Asaas autenticada e correlacionada por conta/empresa/parcela → ledger V11 → benefício. Não registrar recebimento Asaas como recibo `internal_eva`.
5. Falta sessão/retorno PA integrado e teste autenticado no portal MobiMedical. Parâmetros de retorno não são prova de atendimento concluído.
6. Candidato ainda está dirty e requer revisão consolidada, certificação do SHA final, reconciliação de migrations/Functions e evidência de ambiente-alvo. Nenhum estado READY do passport deve ser confundido com aprovação de release.

## Limites da aceleração

Selftest da aceleração passou. `eva-changed` classificou o delta completo como UNKNOWN, e `prewarm` indicou Deno ausente no PATH. Há imagem Docker Deno disponível, mas não foi usada para certificação nesta rodada. O CLI Supabase local foi localizado e incluído apenas no PATH do processo, sem instalação global.

O resultado de `eva-next` referenciou receipt antigo do SHA `6c715213`; não foi aceito como evidência do candidato atual. Preservar os gates de risco e campanhas pausadas.
