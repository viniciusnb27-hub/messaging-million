## Resumo

Integra o candidato local de fechamento de CRM/disparos, financeiro/Asaas,
clínica e navegação Academy. A promoção para produção foi autorizada separadamente,
condicionada aos gates; campanhas permanecem pausadas. Não autoriza envio, cobrança,
payout, atendimento real nem ativação de provedores.

### Correções

- Opt-out canônico, membership revalidada, Inbox idempotente e entrega UNKNOWN
  sem retry/prova inventada pelo navegador.
- Correlação Asaas governada, proteção contra dupla liquidação, vínculo de
  contrato, tarifa separada de tributo e estorno compensatório.
- Portal clínico com operação selecionada, trial/quota concorrentes, dependente
  com identidade própria, fluxo legado encaminhado e reconciliação com evidência.
- Rota administrativa Academy separada, acervo/histórico preservados e leitura
  protegida de saldo Asaas.
- Modo global preparado com opt-in adicional **desligado por padrão**; nenhuma
  configuração existente é ativada.

### Pacote de publicação

Quatro migrations novas: `20260906161624`, `20260906161626`,
`20260906161627`, `20260906173514`. O reconciliador existente deve confirmar
exatamente esse delta remoto, sem reaplicar histórico ou usar `--include-all`.

Novo manifesto `closure_20260906`: 13 Functions, incluindo todos os consumidores
transitivos dos arquivos compartilhados modificados. Sem prune; mantém o JWT
correspondente ao inventário. Os quatro consumidores cujo JWT era o default
agora têm configuração explícita equivalente (`true`).

### Evidência local

- Suíte completa: 289 arquivos / 1.399 testes; reexecução final afetada: 16 / 87.
- E2E: 34 casos sintéticos desktop/mobile; não equivalem a autenticação real ou
  recibo de fornecedor. O contexto loopback da nova suíte usa bypass de CSP apenas
  nos testes, sem mudar a CSP da aplicação.
- TypeScript, build, Deno dos quatro entrypoints diretamente alterados, lint,
  formatação e secret scan locais aprovados.
- Fixtures PostgreSQL de concorrência, financeiro/estorno, trial/quota e dispatch
  aprovadas; quatro migrations aplicadas em schema completo descartável e 14
  asserções pgTAP de fechamento financeiro aprovadas.
- Preflight de pacote e inventário/configuração Edge aprovado. CI completo ainda
  é obrigatório antes do merge/promover.

### Limites preservados

Recebimentos parciais/chargeback não terminal ficam HELD para reconciliação;
devolução da tarifa requer recibo próprio. Entrega UNKNOWN exige reconciliação.
Acervo Academy/SSO e certificações reais não são presumidos a partir de scores
históricos. Não há mudança de credenciais nem de runtime.env nesta promoção.

Detalhes: `docs/operations/eva-final-closure-evidence-20260906.md` e
`docs/operations/eva-final-closure-promotion-fullschema-20260906.md`.
