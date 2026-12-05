# EVA — fechamento local de 6 de setembro de 2026

## Decisão

Candidato local implementado; **não certificado para produção**. Base:
`2c76c0907e0af4f3ab9ac1b56cc7602563f3bf24`; branch
`codex/eva-final-closure-20260906`. O commit que contém este documento identifica
o candidato. Não houve push, merge, migração remota, deploy, cobrança, atendimento
real ou disparo autorizado nesta execução.

## Alterações implementadas

| Área            | Resultado local                                                                                                                                                                                                                                                                                 | Limite da evidência                                                                                                                             |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| CRM e campanhas | Opt-out persistido, supressão canônica e cancelamento de contatos ainda reclamáveis; replay concorrente deduplicado mesmo com CNPJ nulo. Membership ativa revalidada ao iniciar/resolver campanha e no transporte.                                                                              | Não existe atomicidade distribuída que desfaça uma chamada já aceita pelo provider antes do opt-out. Canário real continua bloqueado.           |
| Inbox           | Envio manual usa a autoridade comum de entrega, chave idempotente e compare-and-set; repetição concorrente não cria uma segunda auditoria.                                                                                                                                                      | Timeout ambíguo permanece `delivery_unknown`, sem reenvio automático.                                                                           |
| UNKNOWN         | RPCs de resolução não fabricam `sent`/`accepted` nem autorizam retry de uma entrega ambígua; cancelamento permanece permitido ao titular com membership ativa.                                                                                                                                  | A reconciliação com recibo do provider é um gate separado. Algumas telas podem ainda oferecer ações que o servidor agora nega.                  |
| Asaas           | Comando de correlação com autorização e vínculo empresa/conta/contrato/parcela/produto/beneficiário. Worker propaga `source_contract_id` e bloqueia contrato cancelado, conta/valor incompatíveis e recebimento anterior.                                                                       | Não cria cobrança e não executa o worker remoto. Eventos parciais ficam `HELD`, exigindo reconciliação.                                         |
| Financeiro      | Taxa do provider separada de tributo; tarifa no ledger existente; comissão PJ e franquia exercitadas com funções reais extraídas das migrations. Estorno terminal reverte recebimento, parcela, benefício e lançamentos/ajustes aplicáveis, inclusive com gates de nova apropriação desligados. | Chargeback não terminal fica `HELD`. Devolução da tarifa requer recibo próprio e não é presumida. Não há retomada automática de eventos `HELD`. |
| Saldo Asaas     | Leitura protegida por papel/empresa, com conta de produção não ambígua, timeout e redirecionamento negado. Saldo não é tratado como receita ou benefício.                                                                                                                                       | Sem chamada autenticada ao saldo real nesta execução.                                                                                           |
| Clínica         | Portal respeita operação selecionada e elegibilidade de teste; fluxo legado do chat encaminha ao portal governado, sem criar consulta diretamente. Reconciliação de PA exige referência e hash do recibo. Dependente usa identidade própria.                                                    | O chat não ganha um segundo executor clínico; encaminha ao executor existente do portal. Recibo sintético não comprova atendimento real.        |
| Academy         | Rota administrativa separada para visão de evidências, com guard e navegação; percurso Seller/Supervisor preservado. Scores históricos não viram certificação automática.                                                                                                                       | Nenhum curso, progresso ou certificado foi copiado/recriado. Autoridade do acervo/SSO e certificação histórica real ainda exigem validação.     |

## Verificação realizada

- Suíte completa Vitest em Node 22: **289 arquivos, 1.399 testes aprovados**.
- E2E completo: **34 testes aprovados**, incluindo desktop/mobile e 10 casos da
  nova suíte de fechamento. As jornadas usam sessão/API sintéticas, bloqueiam
  chamadas externas e a nova suíte usa `bypassCSP` apenas no contexto de teste
  loopback. Não são prova de login real, CSP publicada ou fornecedor real.
- TypeScript e build local aprovados; Deno check aprovado para `send-message`,
  `process-message`, `asaas-balance-read` e `eva-finance-asaas-correlation`.
- Fixture clínica isolada: 12 verificações, incluindo duas conexões concorrentes
  para teste gratuito/quota, dependente, revogação e reconciliação.
- Fixture financeira isolada: correlação/replay, negativa de autorização,
  contrato cancelado, recebimento parcial anterior, conta incorreta, taxa ausente,
  duas conexões para um único pagamento/recebível/benefício, comissão e franquia
  reais, estorno repetido e compensação com gates desligados.
- Fixture dispatch isolada: opt-out concorrente, supressão única, cancelamento,
  grants, membership no início/resolução e negativa de retry/prova inventada.
  Modo global: opt-in desligado por padrão, hash canônico, revogação de modo,
  teto da allowlist preservado, rollback no gate final e tentativa concorrente única.
- Fixtures PostgreSQL usam dados sintéticos e rede desabilitada. Alguns helpers
  de autenticação/capability e tabelas são mínimos: **não substituem o schema
  integral, pgTAP completo ou CI de migrations**.
- A suíte completa antecedeu os últimos reforços SQL. Esses reforços são
  verificados novamente nas fixtures e nos testes afetados antes do commit.
  Duas repetições dos testes afetados apresentaram timeout na espera inicial de
  catálogo do teste de especialidade. A espera dessa asserção foi ajustada de
  1 para 5 segundos, sem mudar o resultado exigido. Reexecução final em Node 22
  com dois workers: **16 arquivos e 87 testes aprovados**.
- Lint global encontrou somente formatação nos arquivos finais; corrigida e
  revalidada nos arquivos afetados. TypeScript, formatação e diff-check aprovados.
  Varredura de segredos do patch integrada ao fechamento, sem vazamentos encontrados.

## Reprodução local

Usar Node 22 e dependências do lockfile. Os verificadores de financeiro e clínica
recusam banco de desenvolvimento conveniente: exigem fixtures descartáveis sem
rede, sem portas publicadas e sem mounts do workspace.

```sh
pnpm exec vitest run --maxWorkers=2 --testTimeout=15000
pnpm exec tsc --noEmit
pnpm exec eslint . --quiet
pnpm build
pnpm exec playwright test
node scripts/verify-dispatch-closure-local.mjs
FINANCE_CLOSURE_FIXTURE_DOCKER=eva-finance-closure-fixture-20260906 node scripts/verify-finance-closure-local.mjs
node scripts/verify-clinic-closure-local.mjs
```

O verificador dispatch cria/remove somente seu próprio container. O financeiro
usa rollback e um banco descartável para corrida; a clínica cria/remove apenas
seu banco de fixture. Não apontar esses comandos para produção.

## Gates que permanecem abertos

1. Modo global preparado por decisão explícita do usuário, **sem ativação**.
   A quarta migration alinha validação, reserva e conferência por tentativa/hash,
   preserva allowlist e exige um opt-in adicional que nasce `false`. Nenhum
   controle existente é ligado; a política não tem escrita concedida ao browser
   nem ao service role. Ativação futura exige ato governado separado. Disparos pausados.
2. Validar autoridade do acervo Academy/SSO, matrícula, conclusão e certificado
   reais; validar scores históricos e read model de equipe antes de conceder
   certificação ou visão adicional ao Supervisor.
3. Rodar CI completo e validação das quatro novas migrations no schema integral;
   reconciliar forward-only e fazer dry-run remoto autorizado. Não reaplicar
   histórico nem usar `--include-all` como reparo.
4. Validar sessões autenticadas reais por papel e a cadeia comercial completa
   com recibos autorizados. Testes de componentes, SQL e mocks cobrem partes
   complementares, não uma única transação real ponta a ponta.
5. Aprovar canários mínimos de Asaas, MobiMedical e voz, com escopo, retenção,
   takeover, scheduler e kill switch. Salvy segue desativada; conectores públicos
   fora deste fechamento.
6. Autorizar publicação; então exigir CI terminal no mesmo SHA, recibo do workflow,
   migrations/Functions reconciliadas, `/readyz` com SHA correspondente e rotas
   autenticadas. A leitura de produção às 16:14 UTC ainda correspondia à base,
   não a este candidato.

## Governança

Worktree anterior e seu laboratório preservados. A formatação pendente do documento
do laboratório foi corrigida separadamente, sem incorporar seus dados/configuração
ao candidato. Cápsula de escopo adjacente e arquivos de teste compõem o handoff.
Supabase foi tratado com migrations novas e verificação isolada; a revisão React
orientou a separação das telas e dos estados sem abrir permissões globais.
