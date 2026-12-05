# Importação Celomar: modelos de planilha

Estes cinco modelos trazem para o EVA Flow as vendas parceladas e as locações
que o Celomar já tem em andamento, com as parcelas já pagas e as em aberto.
Os dados de exemplo são fictícios. Apague as linhas de exemplo antes de
preencher.

| arquivo        | uma linha por                                    | obrigatório            |
| -------------- | ------------------------------------------------ | ---------------------- |
| `clientes.csv` | cliente ou motorista (pessoa física ou empresa)  | sim                    |
| `veiculos.csv` | veículo vendido ou alugado                       | sim                    |
| `vendas.csv`   | venda parcelada                                  | quando houver vendas   |
| `parcelas.csv` | parcela de venda ou semana de locação já lançada | não, mas recomendado   |
| `locacoes.csv` | locação semanal                                  | quando houver locações |

## Regras gerais

- Salve como CSV separado por ponto e vírgula (`;`), codificação UTF-8. É o
  formato padrão do Excel em português ("CSV UTF-8 (separado por vírgulas)").
  Vírgula e tabulação também são aceitas como separador.
- A primeira linha é o cabeçalho. Use os nomes das colunas do modelo. Acentos,
  maiúsculas e espaços no cabeçalho são ignorados (`Código Cliente` vale como
  `codigo_cliente`).
- Datas: `dd/mm/aaaa` (também aceita `aaaa-mm-dd`).
- Valores em reais com vírgula decimal: `1.234,56`, `1234,56` ou `R$ 1.234,56`.
- Percentuais com vírgula: `1,99` quer dizer 1,99%. O símbolo `%` é opcional.
- CPF e CNPJ com ou sem pontuação. Os dígitos verificadores são conferidos.
- Placa no padrão antigo (`ABC1234`) ou Mercosul (`ABC1D23`), com ou sem hífen.
- Os códigos (`codigo_cliente`, `codigo_veiculo`, `numero_contrato`) ligam as
  planilhas entre si e não podem se repetir.

## clientes.csv

| coluna           | obrigatória | observação                                  |
| ---------------- | ----------- | ------------------------------------------- |
| `codigo_cliente` | sim         | código usado nas outras planilhas           |
| `nome`           | sim         | nome completo ou razão social               |
| `cpf_cnpj`       | sim         | CPF para pessoa física, CNPJ para empresa   |
| `telefone`       | recomendada | celular com DDD; usado na régua de cobrança |
| `email`          | recomendada |                                             |
| `observacoes`    | não         | não é importada                             |

Motoristas de locação também entram aqui, sempre com CPF.

## veiculos.csv

| coluna                         | obrigatória | observação     |
| ------------------------------ | ----------- | -------------- |
| `codigo_veiculo`               | sim         |                |
| `placa`                        | sim         |                |
| `renavam`                      | não         | 9 a 11 dígitos |
| `chassi`                       | não         | 17 caracteres  |
| `marca`, `modelo`              | sim         |                |
| `versao`, `cor`, `combustivel` | não         |                |
| `ano_fabricacao`, `ano_modelo` | sim         | quatro dígitos |
| `quilometragem`                | não         | número inteiro |
| `valor_compra`, `data_compra`  | não         |                |

## vendas.csv

| coluna                             | obrigatória | observação                                                                                                                         |
| ---------------------------------- | ----------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `numero_contrato`                  | sim         | número do contrato no Celomar, mantido no sistema                                                                                  |
| `codigo_cliente`, `codigo_veiculo` | sim         | precisam existir nas outras planilhas                                                                                              |
| `data_venda`                       | sim         |                                                                                                                                    |
| `valor_venda`                      | sim         | preço total do veículo                                                                                                             |
| `valor_entrada`                    | não         | padrão 0                                                                                                                           |
| `valor_financiado`                 | sim         | valor parcelado, sem juros; entrada + financiado não pode passar do valor da venda                                                 |
| `taxa_juros_mensal`                | não         | juros do parcelamento ao mês; 0 = sem juros (padrão). Com juros, a amortização é Tabela Price e a periodicidade precisa ser mensal |
| `numero_parcelas`                  | sim         |                                                                                                                                    |
| `data_primeira_parcela`            | sim         |                                                                                                                                    |
| `periodicidade`                    | não         | `MENSAL` (padrão) ou `SEMANAL`                                                                                                     |
| `multa_atraso`                     | não         | % única por atraso (o CDC limita a 2%)                                                                                             |
| `juros_mora_mensal`                | não         | % ao mês, proporcional aos dias de atraso                                                                                          |
| `carencia_dias`                    | não         | dias após o vencimento antes de cobrar multa e mora                                                                                |

## parcelas.csv

O cronograma é importado **exatamente como está na planilha**: o sistema não
recalcula valores nem datas. Liste todas as parcelas do contrato, pagas e em
aberto.

| coluna            | obrigatória              | observação                                                                           |
| ----------------- | ------------------------ | ------------------------------------------------------------------------------------ |
| `numero_contrato` | sim                      | de `vendas.csv` ou `locacoes.csv`                                                    |
| `numero_parcela`  | sim                      | 1, 2, 3... sem repetir no mesmo contrato                                             |
| `vencimento`      | sim                      |                                                                                      |
| `valor`           | sim                      | valor da parcela, com os juros do parcelamento                                       |
| `valor_pago`      | não                      | vazio ou 0 = em aberto; igual ou maior que o valor = paga; menor = pagamento parcial |
| `data_pagamento`  | quando houver valor pago | não pode ser futura                                                                  |

Parcelas pagas entram como liquidadas, **sem gerar cobrança no Asaas**.
Parcelas em aberto ficam disponíveis para a régua de cobrança emitir Pix ou
boleto normalmente; as vencidas aparecem como atrasadas.

Venda sem linhas aqui: o sistema gera o cronograma a partir de
`valor_financiado`, `taxa_juros_mensal`, `numero_parcelas` e
`data_primeira_parcela`, com todas as parcelas em aberto.

Locação sem linhas aqui: as cobranças semanais começam em
`data_primeira_cobranca`, que por isso não pode estar no passado. Para
locações em andamento, lance as semanas já cobradas nesta planilha; o sistema
continua a partir da última.

### Conferência da soma

Para cada venda com parcelas, o sistema compara a soma das parcelas com o
esperado: o valor financiado, quando não há juros, ou o total da Tabela Price.
Diferença de até 1 centavo por parcela é tratada como arredondamento. Acima
disso, a simulação mostra um alerta e você pode importar o cronograma como
veio, depois de confirmar que revisou os alertas.

## locacoes.csv

| coluna                                               | obrigatória                  | observação                                            |
| ---------------------------------------------------- | ---------------------------- | ----------------------------------------------------- |
| `numero_contrato`                                    | sim                          |                                                       |
| `codigo_cliente`                                     | sim                          | locatário                                             |
| `codigo_motorista`                                   | quando o locatário é empresa | precisa ter CPF; vazio = o próprio cliente            |
| `codigo_veiculo`                                     | sim                          |                                                       |
| `data_inicio`                                        | sim                          |                                                       |
| `data_fim`                                           | não                          |                                                       |
| `valor_semanal`                                      | sim                          |                                                       |
| `caucao`                                             | não                          |                                                       |
| `data_primeira_cobranca`                             | não                          | padrão: `data_inicio`                                 |
| `quilometragem_inicial`                              | não                          |                                                       |
| `plataforma`                                         | não                          | `UBER`, `99` etc.                                     |
| `multa_atraso`, `juros_mora_mensal`, `carencia_dias` | não                          | como em vendas; locação não tem juros de parcelamento |

## Como importar

1. Em **Importações**, abra **Importação Celomar**.
2. Baixe os modelos, preencha e envie os arquivos.
3. Clique em **Simular**. Nada é gravado nesta etapa. A simulação mostra cada
   erro com arquivo, linha e coluna, os alertas e a prévia dos contratos.
4. Corrija os erros e envie de novo, ou importe só os contratos sem erro.
5. Confirme. Reenviar a mesma planilha não duplica nada: contratos já
   importados são reconhecidos pelo número e pulados.
