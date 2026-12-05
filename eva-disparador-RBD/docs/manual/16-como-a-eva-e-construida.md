---
titulo: Como a Eva é construída e publicada (Éden)
resumo: O Éden em linguagem simples, só para leitura: como uma mudança nasce, vira trem, passa pelos testes e só liga com a aprovação do dono.
icone: workflow
---

# Como a Eva é construída e publicada (Éden)

O **Éden** é o nome do método que a equipe usa para construir e publicar a Eva. Ele não é mais uma tela do sistema: virou este capítulo, só de leitura (decisão do dono, 26/10/2026). Por trás, tudo continua funcionando igual. Não há botão aqui: ninguém registra, aprova ou liga nada por este capítulo.

## A ideia em uma frase

Toda mudança na Eva nasce pequena, é testada sozinha, viaja num **trem** junto com outras mudanças e só chega aos clientes depois que o **dono aprova**. O que mexe com o mundo lá fora (mensagem, cobrança, nota fiscal, anúncio) nasce **desligado**.

```mermaid
flowchart TD
  A([Decisão ou pedido do dono]) --> B[Uma mudança pequena, com testes]
  B --> C[Testes automáticos verdes]
  C --> D[Entra num trem com outras mudanças]
  D --> E[Testes do trem verdes]
  E --> F{Dono aprova?}
  F -- não --> B
  F -- sim --> G[Publicação em produção]
  G --> H([Função nova chega desligada])
  H --> I[Canário: liga para poucos]
  I --> J([Liga para todos com o aceite do dono])
```

## O que é um trem

- Um **trem** é um pacote de mudanças que sai junto, num horário combinado. Cada trem tem um nome e um número (por exemplo, o trem 23 de 26/10).
- Juntar as mudanças evita publicar uma de cada vez e permite testar todas juntas antes.
- O trem tem uma lista fechada do que pode sair. O que não está na lista não sai, mesmo que já esteja pronto.
- Se algo dá errado depois, a correção vai num trem novo. Nunca se "volta no tempo" em produção.

## O que é uma migration

- O banco de dados guarda tudo da Eva: clientes, contratos, pagamentos, regras.
- Uma **migration** é uma mudança no banco: uma regra nova, um campo novo, uma correção de cálculo.
- Cada migration tem um número em ordem de data. A produção só aceita números maiores que o último aplicado, por isso às vezes uma migration é renumerada antes de entrar no trem.
- Migration só **acrescenta ou corrige**. Ela não apaga histórico de cliente nem de dinheiro.

## O que é uma função desligada (flag)

- Muitas funções da Eva têm uma **chave** de liga e desliga, por empresa.
- Função nova chega **desligada**. Publicar não é ligar: a função fica pronta, esperando.
- Ligar é uma decisão do dono, com motivo registrado. Desligar também é possível a qualquer momento, sem perder dados.
- O passo a passo de cada chave fica com a equipe técnica, no documento "Como ligar as funções desligadas". As chaves que mais importam para a Diretoria estão em [Operação e tecnologia](operacao-e-tecnologia.md).

## O que é um canário

- **Canário** é ligar uma função para poucos primeiro: um chip, uma empresa, um grupo pequeno de clientes.
- Se tudo correr bem por um tempo, liga para todos. Se aparecer problema, só os poucos foram afetados e a função é desligada.
- O nome vem dos mineiros, que levavam um canário para a mina para perceber o perigo antes de todo mundo.

## A aprovação do dono

- Nada vai para os clientes sem o **aceite do dono**. No trem, isso fica escrito num comentário de aprovação, com a data e o que foi aprovado.
- Áreas sensíveis (dinheiro, login, dados de paciente, permissões) pedem revisão de uma pessoa além dos testes.
- Decisões de regra de negócio (preço, comissão, status do cliente) são sempre do dono. A equipe implementa e mostra como ficou; o dono decide.

## Os testes que protegem a Eva

- **Testes automáticos** rodam a cada mudança: conferem telas, regras de dinheiro e o banco de dados num ambiente de teste, sem dado real.
- **Homologação** é uma cópia da Eva para testar com dados de mentira antes da produção.
- Uma mudança só entra no trem com os testes verdes, e o trem só sai com os testes do trem verdes.

## Onde isso aparece hoje

- As regras de negócio que o dono decidiu estão nos capítulos deste Manual, principalmente em [Status do cliente e dono do lead](status-e-leads.md) e em [Decisões pendentes](decisoes-pendentes.md).
- O passo a passo técnico de um trem (escopo, prévia, aplicação, conferência) está em [Release por trens](release-por-trens.md), e o estado de cada trem e chave em [Chaves e estado dos trens](flags-e-estado-dos-trens.md).
- O que muda em cada trem fica registrado pela equipe técnica. Para a Diretoria, o que importa é: o que entrou, se está ligado ou desligado e o que falta o dono decidir.
- As antigas telas do Éden (visão geral, consultar, fichas, simular, regras) agora abrem este capítulo.
