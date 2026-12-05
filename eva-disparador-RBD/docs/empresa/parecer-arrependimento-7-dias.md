# Parecer técnico: arrependimento de 7 dias

Documento para o dono levar ao advogado. Explica o que o sistema faz hoje, o risco e as opções. **Não é parecer jurídico**: a decisão final é do advogado. Escrito em 22/10/2026.

## 1. A pergunta

O dono decidiu, em 22/10/2026, **não oferecer** a desistência de 7 dias no plano MobiMedical. Motivo: o cliente faz uma **consulta grátis antes de contratar**, então já conhece o serviço.

O plano é vendido **pela internet (portal do paciente) e pelo WhatsApp**. O art. 49 do Código de Defesa do Consumidor dá ao consumidor 7 dias para desistir de compra feita fora do estabelecimento comercial, com devolução do que pagou. A regra é de ordem pública: em geral, cláusula que a afasta é nula (art. 51 do CDC).

Pergunta ao advogado: **podemos deixar de oferecer a desistência de 7 dias? Se não, como reduzir o prejuízo (por exemplo, descontar o que foi usado)?**

## 2. O que o sistema faz hoje

O plano é mensal, pré-pago, com fidelidade de 12 meses que começa no primeiro pagamento confirmado. Fora dos 7 dias, cancelar antes do fim da fidelidade custa multa de 30% sobre as mensalidades que faltam ([Regras comerciais](regras-comerciais.md)).

Nos 7 primeiros dias após a ativação, quando o titular é **pessoa física** (empresa não tem esse direito):

| O que acontece            | Hoje                                                                        |
| ------------------------- | --------------------------------------------------------------------------- |
| Multa                     | zero                                                                        |
| Acesso ao plano           | termina na hora do cancelamento                                             |
| Pronto atendimento pago   | termina na hora do cancelamento                                             |
| Dependentes               | perdem o acesso junto                                                       |
| Devolução do dinheiro     | **manual**: o sistema avisa o financeiro, que estorna no Asaas o valor pago |
| Consultas já feitas       | não são descontadas da devolução (devolução integral)                       |
| Termos de Uso (versão v1) | prometem: "pode desistir do plano em até 7 dias da ativação, sem multa"     |

O cliente faz a desistência sozinho no portal (aba Financeiro). O sistema guarda quem cancelou, quando, o valor mostrado e a versão dos Termos aceita.

A desistência hoje é controlada por uma chave no sistema (`eva.patient_plan_withdrawal_period`), **ligada**. Ela pode ser desligada por empresa, com motivo registrado. Desligada, cancelar nos 7 primeiros dias vira cancelamento comum: multa de 30% e acesso até o fim do mês pago.

## 3. O risco de desligar

- Cláusula que retira o direito do art. 49 tende a ser considerada **nula**. O cliente pode pedir a devolução no Procon ou na Justiça mesmo com os Termos dizendo o contrário.
- Cobrar a multa de quem desistiu em 7 dias pode gerar devolução **em dobro** do que foi cobrado indevidamente (art. 42, parágrafo único, do CDC), mais custo de processo e de reclamação.
- A consulta grátis antes da compra **pode** ser um argumento (o cliente conheceu o serviço), mas não está na lei como exceção. Só o advogado pode dizer se vale.
- Mudar a regra exige **nova versão dos Termos de Uso**: a v1 promete os 7 dias, e quem já aceitou a v1 continua com esse direito.

## 4. Opções para o advogado avaliar

1. **Manter como está** (devolução integral, acesso termina na hora). Risco jurídico mínimo. Custo: devolver o mês de quem desistir, mesmo que tenha usado.
2. **Manter a desistência, descontando o que foi usado.** Exemplo: devolver o valor pago menos as consultas pagas já feitas nos 7 dias, ou proporcional aos dias. Precisa de texto claro nos Termos e no momento da compra. O sistema hoje **não** faz esse desconto: seria uma mudança pequena (o financeiro já recebe a lista de pagamentos; faltaria calcular o uso).
3. **Desligar a desistência.** Só com parecer do advogado aprovando. Exige nova versão dos Termos. A chave já existe; desligar não precisa de programação.

Recomendação técnica: **opção 1 ou 2** até o advogado responder. A chave fica ligada.

## 5. O que o advogado pode pedir ao sistema

- Mudar o texto dos Termos de Uso (gera nova versão; o portal pede novo aceite).
- Descontar uso na devolução (opção 2): uma tarefa de programação, sem mexer no Asaas.
- Desligar a chave (opção 3): uma ação no sistema, com motivo registrado.

Nenhuma dessas mudanças vai para produção sem o "sim" do dono.
