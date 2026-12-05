<!--
MINUTA para decisão do dono. NÃO publicada: não altera src/lib/patient-terms-of-use-content.ts
nem a versão vigente dos Termos (v1). Se o dono aprovar, a publicação gera a versão 2, com novo
aceite de todos os pacientes, e exige o texto do portal igual a este (teste de paridade).
-->

# Minuta: Termos de Uso, versão 2 (regra "cancelou, perde o acesso na hora")

## O que muda em relação à versão 1

A versão 1 (cláusula 9) diz que, ao cancelar, o acesso continua **até o fim do ciclo já pago**. O dono quer a regra
**"cancelou, perde o acesso na hora"**. Isso contradiz a decisão 3 de 16/10/2026 (acesso até o fim do ciclo). Antes
de publicar, o dono confirma as duas pontas abaixo.

## Pontos para o dono decidir

1. **Devolução do ciclo já pago.** Hoje não há devolução. Com corte imediato, cobrar o mês inteiro e cortar o acesso
   no mesmo dia pode ser tratado como prática abusiva (Código de Defesa do Consumidor). Opções:
   a) sem devolução, deixando isso bem claro antes de confirmar o cancelamento (mais risco jurídico);
   b) devolução proporcional dos dias não usados (mais seguro; a devolução continua manual);
   c) manter o fim do ciclo pago (regra atual).
   **Recomendação: revisão do advogado antes de publicar a opção (a).**
2. **Pós-pago (empresas).** O corte na hora vale para o acesso; a fatura do mês em curso segue proporcional até o dia do cancelamento.
3. **Dependentes.** Perdem o acesso junto com o titular, na hora (a tela de dependentes já trabalha assim para quem sai do plano).
4. **Direito de arrependimento** (7 dias, sem multa) continua igual.

## Texto proposto para a cláusula 9 (trecho que muda)

> ## 9. Cancelamento e multa por cancelamento antecipado
>
> Você pode cancelar o plano a qualquer momento pela aba Financeiro.
>
> **O cancelamento encerra o acesso ao atendimento do plano na hora, inclusive o dos seus dependentes.** Antes de
> confirmar, o Portal mostra o que acontece com o acesso, o valor exato da multa (se houver), a data de fim da
> fidelidade e os meses não utilizados. O cancelamento só é feito depois que você confirma.
>
> O cancelamento encerra a cobrança das mensalidades seguintes. _[Opção a]_ Não há devolução do ciclo já pago.
> _[Opção b]_ Devolvemos o valor proporcional aos dias do ciclo pago que você não usou, em até 10 dias úteis.
>
> (Demais parágrafos da cláusula 9, sobre multa de 30% sobre o período não utilizado, PIX em 5 dias úteis e ausência
> de multa por falha nossa, ficam como na versão 1.)

## Cláusula 10 (dependentes), trecho que muda

> O cancelamento do plano encerra, na hora, o acesso dos dependentes.

## Onde mudar quando aprovado (não feito nesta rodada)

- `src/lib/patient-terms-of-use-content.ts` (texto e hash da versão) e `termos/TERMOS-USO-RASCUNHO.md` (cópia).
- A tela de cancelamento do Financeiro precisa mostrar o aviso de corte imediato; hoje ela promete acesso até o fim do ciclo.
- A regra de acesso no sistema (`coverageUntil` no cancelamento) precisa passar a encerrar na hora, senão o texto e o sistema divergem.
