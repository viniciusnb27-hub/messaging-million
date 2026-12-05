# Status do cliente

[← Índice](README.md) · Anterior: [Regras comerciais](regras-comerciais.md) · Próximo: [Dono e meio do lead](dono-e-meio-do-lead.md)

Decisões do dono em 25/10/2026, conferidas no código do `main` (d9e8ff08) e no banco de produção, só leitura, em 25/10/2026. Cada cliente da MobiMedical tem **um status**. O status diz se há cobrança, se há acesso na LSX e o que o CRM pode fazer. Público: Diretoria, financeiro, revendas e vendedores.

**Estado de cada regra** (em produção, publicado e desligado, em construção ou a confirmar): veja o selo no Manual da Eva. "Publicado, desligado" quer dizer que o código está em produção, mas a chave (flag) está OFF até o dono autorizar. Uma chave pode estar ligada só para uma empresa; o selo mostra o padrão, e a tela de cada função mostra o que está ligado.

## 1. Os 8 status

| Status           | Regra                                                                                                                                                                                                                              | O que gera                                                                                                                                                                                                    |
| ---------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **DEGUSTAÇÃO**   | Teste grátis antes de comprar. A Diretoria escolhe **um** modo por produto: **1 consulta grátis** (padrão; a consulta vale 30 dias para ser usada) **ou 7 dias de acesso**. O prazo conta da **ativação do portal**. Sem cobrança. | Acesso à consulta de teste (plano LSX 207, "Degustação"). Sem PIX e sem comissão. Se contratar, vira PAGANTE.                                                                                                 |
| **CORTESIA**     | Plano que **só a Diretoria autoriza**, e liga ou desliga **pela Eva**. Efeito **imediato na LSX**. Sem cobrança individual. Pode ser **paga por fora** (seção 5).                                                                  | Acesso na LSX enquanto durar. Não gera receita, comissão nem participação.                                                                                                                                    |
| **PAGANTE**      | Paga normal (PIX no portal; empresa por fatura).                                                                                                                                                                                   | Acesso, cobrança, fidelidade de 12 meses, comissão e participação.                                                                                                                                            |
| **DEPENDENTE**   | Sem cobrança individual; **vai pelo titular**.                                                                                                                                                                                     | Acesso próprio no portal e na LSX. Não vê o Financeiro do titular. Segue o status do titular.                                                                                                                 |
| **INADIMPLENTE** | Fatura vencida e ainda **dentro da carência de 10 dias**. O CRM tenta recuperar (lembrete, PIX novo, desconto aprovado); hoje o lembrete não chega ao cliente (WhatsApp transacional em `test_mode`).                              | Régua de cobrança. Continua com acesso na LSX durante a carência.                                                                                                                                             |
| **SUSPENSO**     | Fatura vencida **há mais de 10 dias** (começa no 11º dia). A carência é configurável pela Diretoria, de 0 a 60 dias.                                                                                                               | **Acesso cortado na LSX.** A fidelidade continua contando. Volta ao pagar.                                                                                                                                    |
| **CANCELADO**    | Só quem **tinha plano pago e cancelou**. **Não recebe nada** até nova decisão do dono.                                                                                                                                             | Sem cobrança, régua, follow-up nem campanha. Cancelando pelo portal, o acesso segue até o fim do ciclo pago; a Diretoria pode cortar na hora (decisão do dono, 26/10). Depois do acesso, na LSX fica inativo. |
| **OPORTUNIDADE** | Degustação ou cortesia que **acabou sem pagamento**, ou lead ativo sem plano nenhum. Nunca vira CANCELADO (decisão do dono, 26/10).                                                                                                | Sem plano ativo e sem acesso na LSX. Segue recebendo a oferta do plano e follow-up até comprar ou pedir para sair. Sem comissão.                                                                              |

### Status → cobrança, mensagens, LSX

| Status       | Cobrança                   | Mensagens                                          | LSX                      |
| ------------ | -------------------------- | -------------------------------------------------- | ------------------------ |
| DEGUSTAÇÃO   | Nenhuma                    | Abordagem de venda                                 | Ativo                    |
| CORTESIA     | Nenhuma                    | Só avisos de serviço                               | Ativo                    |
| PAGANTE      | Normal                     | Avisos e relacionamento                            | Ativo                    |
| DEPENDENTE   | Nenhuma (vai pelo titular) | Avisos de serviço                                  | Ativo                    |
| INADIMPLENTE | Régua de recuperação       | Cobrança e recuperação, respeitando o opt-out      | Ativo durante a carência |
| SUSPENSO     | Segue a recuperação        | Recuperação                                        | Inativo                  |
| CANCELADO    | Nenhuma                    | Nada, até nova decisão do dono                     | Inativo                  |
| OPORTUNIDADE | Nenhuma                    | Oferta do plano e follow-up, respeitando o opt-out | Inativo                  |

A coluna "Mensagens" é a regra de negócio. Ela ainda não foi conferida, linha a linha, no código de cada envio.

## 1.1 Fonte única e precedência

- O status é **derivado, nunca gravado à mão**: a função `public.eva_client_status(empresa, clientes)` calcula a partir da cortesia, da degustação, dos pagamentos e do vínculo de titular. Cockpit, BI, Aquisição, Financeiro e CRM leem a mesma fonte.
- Se o cliente cabe em mais de um status, vale o primeiro: **CANCELADO > SUSPENSO > INADIMPLENTE > PAGANTE > DEPENDENTE > CORTESIA > DEGUSTAÇÃO > OPORTUNIDADE**.
- Na LSX: ativos PAGANTE, CORTESIA, DEGUSTAÇÃO, DEPENDENTE e INADIMPLENTE (durante a carência); SUSPENSO, CANCELADO e OPORTUNIDADE ficam inativos.
- **Os 32 pacientes importados da LSX ficam em CORTESIA até o dono revisar um a um.** Ninguém revoga em lote. A concessão automática de cortesia fica **desligada**.
- Cada mudança grava um evento (`status.changed`, `trial.started`, `courtesy.granted`, `payment.overdue` e outros) para auditoria.

## 2. Como um status vira outro

```mermaid
flowchart TD
  D[DEGUSTAÇÃO] -->|contrata| P[PAGANTE]
  D -->|acaba sem pagar| O[OPORTUNIDADE]
  Z[CORTESIA] -->|acaba ou Diretoria desliga| O
  O -->|contrata| P
  P -->|fatura vence| I[INADIMPLENTE]
  I -->|paga| P
  I -->|11º dia sem pagar| S[SUSPENSO]
  S -->|paga| P
  P -->|cancela| C[CANCELADO]
```

- **Carência:** a fatura vence no dia D. Do dia D+1 ao D+10 o cliente é INADIMPLENTE e continua na LSX. No dia D+11 vira SUSPENSO e a LSX inativa o acesso. O padrão é 10 dias.
- **Cortesia** e **Dependente** ficam fora do fluxo de cobrança: a cortesia é ligada e desligada só pela Diretoria; o dependente segue o titular.
- Pagamento que chega **depois do cancelamento** não libera acesso e vira pendência de reembolso da Diretoria.

## 3. Quem pode mudar o status

| Status                                                    | Quem muda                                                                                      |
| --------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| DEGUSTAÇÃO, PAGANTE, INADIMPLENTE, SUSPENSO, OPORTUNIDADE | **O sistema**, por evento (ativação, pagamento, vencimento, fim da degustação ou da cortesia). |
| CORTESIA                                                  | **Só a Diretoria**, no EVA Flow. Vendedor e revenda não concedem.                              |
| CANCELADO                                                 | O cliente (portal) ou a Diretoria.                                                             |
| DEPENDENTE                                                | O titular, ao adicionar o dependente.                                                          |

A Diretoria também muda a carência (0 a 60 dias), com motivo obrigatório. A mudança fica registrada.

## 4. Regras que valem para todos

- A LSX cobra pelas vidas **ativas**; por isso o status precisa chegar à LSX. Ver [Cadastro da Eva na LSX](cadastro-eva-lsx.md).
- Status sem cobrança (DEGUSTAÇÃO, CORTESIA, DEPENDENTE) **não gera comissão** nem participação da revenda.
- Cliente sem status claro **não recebe cobrança nem mensagem**: a regra segura é não agir até a Diretoria decidir.
- O **PA (pronto atendimento) é ilimitado** no período pago, até o fim da validade do plano. Ver [Produtos e preços](produtos-e-precos.md).

## 5. Cortesia pela Diretoria e "paga por fora"

- A Diretoria liga e desliga a cortesia de cada paciente, um por vez, com motivo. Ligar dá acesso na LSX na hora (plano 203). Desligar corta o acesso.
- A cortesia padrão tem prazo de 30 dias, que a Diretoria pode definir na concessão. Antes do fim, a Diretoria recebe um **alerta 7 dias antes**. Sem alerta, a cortesia não é cortada.
- **"Paga por fora (sem cobrança pela Eva)"**: a Diretoria marca quando a clínica recebe por fora. A cortesia fica **sem data de fim**, com o acesso mantido, e continua CORTESIA. Nunca gera cobrança individual nem comissão. Quem desmarca volta a ter data de fim.
- Cortesia que termina sem pagamento vira OPORTUNIDADE, nunca CANCELADO.

## 6. Degustação

- Vendedor, revenda ou Diretoria concede. Uma por cliente, uma por telefone e uma por CPF no produto, para sempre.
- O prazo conta da ativação do portal (não da concessão).
- Quem já paga, deve, já teve plano ou cortesia não recebe degustação.
- Chave: `eva.clinic_trial`. **Hoje está ligada na MobiMedical** (verificado em produção em 25/10/2026). O padrão do sistema é desligado.

## 7. Carência e SUSPENSO

- Carência padrão de **10 dias** depois do vencimento mais antigo em aberto. Configurável pela Diretoria (0 a 60 dias).
- No 11º dia o cliente vira SUSPENSO e a LSX inativa o acesso. A fidelidade continua contando, e o cliente volta ao pagar.
- Ver [Como ligar as funções desligadas](../operations/como-ligar-funcoes-desligadas.md) para o passo a passo da conciliação com a LSX.

## Pontos em aberto (decisão do dono)

1. ✅ **Degustação (decidido pelo dono em 26/10):** o padrão é **1 consulta grátis** (modo CONSULTA, a consulta vale 30 dias para ser usada), não 7 dias. Vale para a MobiMedical e para toda configuração nova (migration 20261026750000). A Diretoria ainda pode escolher 7 dias no card "Degustação do produto" da tela Clientes; a troca só vale para as próximas degustações, e as já concedidas ou em andamento não mudam.
2. ✅ **Cancelar pelo portal mantém o acesso até o fim do ciclo pago; só a Diretoria corta na hora (corte imediato, decidido pelo dono em 26/10).** O mapa da LSX (`private.eva_client_status_lsx_map`) marca CANCELADO como inativo. Quando o estado vira CANCELADO no cancelamento pelo portal, antes ou depois do fim do ciclo, não está confirmado no código: decisão do dono. Exceção: no pós-pago de empresa, as vidas seguem até o fim do mês faturado e então viram CANCELADO.
3. ✅ **Cortesia de 30 dias (confirmado pelo dono em 26/10):** o padrão continua 30 dias (`eva_clinic_courtesy_set`, `p_days` = 30), ajustável na concessão pela Diretoria (1 a 365 dias). Conferido em produção em 26/10: as 32 cortesias têm 30 dias.
4. ✅ **Carência de 10 dias (confirmado pelo dono em 26/10):** fica como está, padrão do código desde o trem 19 (`private.eva_client_status_settings`, sem linha vale 10). Vencida a fatura, o cliente fica INADIMPLENTE e ativo na LSX por 10 dias; no 11º dia vira SUSPENSO.
