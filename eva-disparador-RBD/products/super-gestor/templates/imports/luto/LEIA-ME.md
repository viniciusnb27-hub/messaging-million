# Carteira da Luto Cruzeiro do Sul: modelos de planilha

Estes seis modelos trazem para o Cruzeiro Life a carteira que a Luto já tem:
as famílias, os dependentes, os planos, os contratos, as mensalidades pagas e
em aberto e os vendedores.

**Todos os dados de exemplo são inventados.** Nomes, CPFs, endereços e valores
não são reais. Os valores dos planos (`R$ 10,00`, `R$ 20,00`) são só
exemplo: troque pelo preço real de cada plano. Apague as linhas de exemplo
antes de preencher.

| arquivo            | uma linha por                 | obrigatório                  |
| ------------------ | ----------------------------- | ---------------------------- |
| `titulares.csv`    | família (dados do titular)    | sim                          |
| `dependentes.csv`  | dependente                    | quando houver dependentes    |
| `planos.csv`       | plano vendido                 | sim, quando enviar contratos |
| `contratos.csv`    | contrato                      | recomendado                  |
| `mensalidades.csv` | mensalidade paga ou em aberto | recomendado                  |
| `vendedores.csv`   | vendedor                      | recomendado                  |

## Como as planilhas se ligam

- `codigo_familia` liga o titular aos dependentes e ao contrato. Pode ser o
  número da ficha ou qualquer código, desde que não se repita.
- `codigo_plano` liga o contrato ao plano.
- `numero_contrato` liga a mensalidade ao contrato.
- `codigo_vendedor` liga o contrato ao vendedor.

## Regras gerais

- Salve como CSV separado por ponto e vírgula (`;`), em UTF-8. No Excel:
  "Salvar como" > "CSV UTF-8 (delimitado por vírgulas)". Vírgula e tabulação
  também funcionam como separador. Se o arquivo for salvo como "CSV comum"
  (ANSI), a simulação tenta ler mesmo assim e avisa para conferir os acentos.
- A primeira linha é o cabeçalho. Use os nomes das colunas do modelo. Acentos,
  maiúsculas e espaços no cabeçalho não fazem diferença (`Código Família`
  vale como `codigo_familia`).
- Datas: `dd/mm/aaaa`, por exemplo `05/10/2026`.
- Competência (mês da mensalidade): `mm/aaaa`, por exemplo `10/2026`.
- Valores em reais com vírgula: `1.234,56`, `1234,56` ou `R$ 1.234,56`.
- Percentual com vírgula: `1,5` quer dizer 1,5%. O `%` é opcional.
- CPF com ou sem pontos e hífen. O sistema confere os dígitos. Se o Excel
  apagar o zero da frente do CPF, o sistema recoloca e avisa para conferir.
- SIM ou NAO nas colunas de cobertura (também vale S/N ou X).

## titulares.csv

| coluna                                                               | obrigatória | observação                                  |
| -------------------------------------------------------------------- | ----------- | ------------------------------------------- |
| `codigo_familia`                                                     | sim         | não pode se repetir                         |
| `nome`                                                               | sim         | nome completo do titular                    |
| `cpf`                                                                | sim         | só CPF (pessoa física); não pode se repetir |
| `data_nascimento`                                                    | recomendada |                                             |
| `telefone`                                                           | recomendada | celular com DDD, usado nos avisos           |
| `email`                                                              | não         |                                             |
| `cep`, `endereco`, `numero`, `complemento`, `bairro`, `cidade`, `uf` | não         | `uf` com a sigla, por exemplo `PR`          |
| `observacoes`                                                        | não         | não é importada                             |

## dependentes.csv

| coluna                   | obrigatória | observação                                                                                                                       |
| ------------------------ | ----------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `codigo_familia`         | sim         | precisa existir em `titulares.csv`                                                                                               |
| `nome`                   | sim         |                                                                                                                                  |
| `cpf`                    | não         | criança sem CPF: deixe em branco                                                                                                 |
| `data_nascimento`        | sim         |                                                                                                                                  |
| `parentesco`             | sim         | `CONJUGE`, `FILHO`, `FILHA`, `PAI`, `MAE`, `SOGRO`, `SOGRA`, `NETO`, `NETA`, `IRMAO`, `IRMA`, `ENTEADO`, `ENTEADA`, `OUTRO` etc. |
| `cobertura_funeral`      | não         | vazio = SIM                                                                                                                      |
| `cobertura_telemedicina` | não         | vazio = conforme o plano                                                                                                         |
| `data_inclusao`          | não         | quando o dependente entrou no plano                                                                                              |

## planos.csv

| coluna                | obrigatória | observação                                     |
| --------------------- | ----------- | ---------------------------------------------- |
| `codigo_plano`        | sim         | não pode se repetir                            |
| `nome_plano`          | sim         |                                                |
| `valor_mensal`        | sim         | preço da mensalidade                           |
| `valor_adesao`        | não         | taxa de adesão, se houver                      |
| `parcelas_adesao`     | não         | em quantas vezes a adesão é paga               |
| `max_dependentes`     | não         | limite de dependentes; acima disso há um aviso |
| `carencia_dias`       | não         | dias de carência                               |
| `inclui_telemedicina` | não         | SIM ou NAO                                     |

Preço, adesão, carência e limite de dependentes ainda serão confirmados pela
Luto. Enquanto isso, use os valores que estão em vigor hoje.

## contratos.csv

| coluna              | obrigatória      | observação                                                            |
| ------------------- | ---------------- | --------------------------------------------------------------------- |
| `numero_contrato`   | sim              | não pode se repetir                                                   |
| `codigo_familia`    | sim              | precisa existir em `titulares.csv`                                    |
| `codigo_plano`      | sim              | precisa existir em `planos.csv`                                       |
| `data_adesao`       | sim              | não pode ser futura                                                   |
| `dia_vencimento`    | sim              | de 1 a 31                                                             |
| `situacao`          | sim              | `ATIVO`, `SUSPENSO` ou `CANCELADO`                                    |
| `data_cancelamento` | quando cancelado |                                                                       |
| `codigo_vendedor`   | não              | precisa existir em `vendedores.csv`                                   |
| `valor_mensal`      | não              | só se for diferente do plano; vazio = valor do plano                  |
| `forma_pagamento`   | não              | `PIX`, `BOLETO`, `CARNE`, `CARTAO`, `DEBITO_AUTOMATICO` ou `DINHEIRO` |
| `multa_atraso`      | não              | no máximo 2% (limite do Código de Defesa do Consumidor)               |
| `juros_mora_mensal` | não              | sugestão: 1% ao mês; acima disso há um aviso                          |

Multa e juros vazios: vale a regra da empresa, que ainda será definida com a
Luto (sugestão: multa de 2% e juros de 1% ao mês).

## mensalidades.csv

| coluna            | obrigatória              | observação                                          |
| ----------------- | ------------------------ | --------------------------------------------------- |
| `numero_contrato` | sim                      | precisa existir em `contratos.csv`                  |
| `competencia`     | não                      | mês da mensalidade; vazio = mês do vencimento       |
| `vencimento`      | sim                      |                                                     |
| `valor`           | sim                      |                                                     |
| `valor_pago`      | não                      | vazio ou 0 = em aberto; menor que o valor = parcial |
| `data_pagamento`  | quando houver valor pago | não pode ser futura                                 |
| `forma_pagamento` | não                      | como em contratos                                   |

Cada contrato só pode ter uma mensalidade por competência.

## vendedores.csv

| coluna            | obrigatória | observação                    |
| ----------------- | ----------- | ----------------------------- |
| `codigo_vendedor` | sim         | não pode se repetir           |
| `nome`            | sim         |                               |
| `cpf`             | não         |                               |
| `telefone`        | não         |                               |
| `email`           | não         |                               |
| `equipe`          | não         |                               |
| `situacao`        | não         | `ATIVO` (padrão) ou `INATIVO` |

A comissão de cada vendedor ainda será definida com a Luto e não entra nesta
planilha.

## Como conferir

1. Em **Importações**, abra **Carteira do plano funerário**.
2. Baixe os modelos, preencha e envie os arquivos.
3. Clique em **Simular carteira**. A conferência acontece só no navegador:
   nada é enviado nem gravado.
4. A tela mostra cada erro com arquivo, linha e coluna, os alertas e a prévia
   de cada família (vidas, contrato, mensalidades pagas, a vencer e vencidas).
   O CPF aparece mascarado.
5. Erros impedem a família de entrar. Alertas não impedem, mas merecem uma
   olhada. Baixe o relatório de erros, corrija a planilha e simule de novo.

## Como gravar a carteira no sistema

A gravação tem três passos: simular, aprovar e gravar. Nada entra no sistema
sem a aprovação de um administrador da Luto.

1. **Simular.** É o passo de cima ("Como conferir"). Só as famílias **sem
   erro** seguem adiante.
2. **Preparar.** Em **3. Gravação**, clique em **Gravar carteira**. O sistema
   confere de novo cada família e compara com o que já está gravado. Ainda não
   cria nada: o lote fica "Aguardando aprovação".
   - O CPF vai direto para o servidor, que guarda só um resumo protegido e uma
     cópia cifrada. O CPF aberto nunca fica no banco.
   - Família ou contrato que já foi gravado antes, com os mesmos dados, não é
     duplicado ("Já gravada").
   - Se uma família ou contrato já gravado vier com dados diferentes, aparece
     como **Conflito** e o lote inteiro para. Corrija a planilha e simule de
     novo.
3. **Aprovar e gravar.** Só um **administrador** da empresa faz este passo.
   Quem não é administrador vê o aviso "Peça a um administrador". O
   administrador:
   - confere a prévia e marca "Conferi a prévia e aprovo a gravação";
   - escolhe as duas opções de cobrança, que começam **desligadas**:
     - "Criar as mensalidades futuras dos planos ativos" (começam no mês
       seguinte à última mensalidade da planilha);
     - "Liberar a cobrança das mensalidades em aberto da planilha";
   - clica em **Aprovar e gravar**. Tudo é gravado de uma vez: se algo der
     errado, nada fica pela metade.

O que a gravação faz:

- cria os titulares, dependentes, famílias, contratos e planos funerários,
  com a data de adesão e a carência da planilha;
- grava as mensalidades da planilha. As pagas entram como **pagas fora do
  sistema** e nunca são cobradas. As em aberto ficam **fora da cobrança** até
  serem liberadas;
- liga cada contrato ao vendedor da planilha (se o vendedor não existir, ele
  é criado, sem CPF).

O que a gravação **não** faz: não emite boleto nem Pix, não fala com o Asaas,
não ativa a telemedicina e não gera comissão.

Depois de gravar, a tela mostra quantas famílias e contratos entraram e o
**número do lote**. Guarde esse número: com ele, a pedido de um
administrador, a Yatta libera depois a cobrança das mensalidades em aberto ou
**desfaz** o lote. Desfazer não apaga nada: os contratos ficam cancelados e as
pessoas inativas. Não dá para desfazer um lote que já tem cobrança emitida,
pagamento ou atendimento.

Faça primeiro no ambiente de testes, com uma amostra pequena, e só depois na
produção, em lotes.

## Como enviar as planilhas para a Yatta

As planilhas têm CPF, data de nascimento e endereço de clientes. São dados
pessoais protegidos pela LGPD. Por isso:

- **Não mande por WhatsApp nem por e-mail comum.**
- Use a pasta compartilhada que a Yatta criar para a Luto, com acesso só para
  as pessoas combinadas. Se precisar mandar um arquivo, compacte em `.zip` com
  senha e passe a senha por outro canal (por exemplo, por telefone).
- Para testes, prefira mandar só uma amostra com os CPFs e nomes trocados.
- Depois da importação, apague as cópias que ficaram no computador e no
  e-mail.
