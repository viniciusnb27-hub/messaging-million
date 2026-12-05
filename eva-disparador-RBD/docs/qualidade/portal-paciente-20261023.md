# Qualidade — Frente 2: portal do paciente (23/10/2026)

Teste de cada tela e estado do portal do paciente antes da venda MobiMedical (segunda, 26/10).
Base: `main` em `f09a9c0c`. Branch: `claude/qa-portal-paciente-20261023`.

## Como foi testado

- **Produção, só leitura** (`paciente.yattatecnologia.com`): `/planos`, `/login`, `/termos` e
  `/privacidade`, em 375 px e desktop. Nenhum formulário foi enviado, nenhum código foi pedido e
  nenhum dado foi alterado.
- **Build de produção local** (`vite build` + `node .output/server/index.mjs`, host
  `paciente.localhost`): as telas logadas rodaram com o BFF simulado no navegador. Nenhuma chamada
  saiu da máquina. Foram percorridos login (PIN recusado, código, reenvio), cadastro, Início,
  Financeiro (Meu plano, dependentes, pessoa adicional, cancelamento com desistência em 7 dias,
  pagamentos), Consultas e Perfil, em 375 px.
- **Revisão de código** das telas de autenticação e das telas de conta e financeiro, conferindo
  cada código de erro do servidor (RPCs e Edges) contra as mensagens da tela.
- **Testes unitários**: `bunx vitest run tests/unit/patient-` → 84 arquivos e 840 testes passando (19 pulados).
  Typecheck sem erro.

## Bloqueantes de venda (corrigidos neste PR)

1. **Desistência em 7 dias contradizia o servidor.** Quando o motivo é `WITHDRAWAL_PERIOD`, o
   servidor corta o acesso na hora (inclusive dos dependentes) e abre uma pendência de reembolso
   para o C-Level (migrations `20261019230400` e `20261023110400`). A tela dizia "o acesso continua
   até o fim do mês já pago" e não falava em devolução. Agora a prévia, a confirmação e o cartão do
   contrato cancelado dizem: o acesso termina na hora, o valor pago é devolvido e a equipe entra em
   contato. O pedido nunca pago (rascunho) mostra "nada foi cobrado", sem meses nem fidelidade.
   O plano suspenso explica que cancelar encerra o contrato.
2. **Recusas da contratação viravam "tente novamente" sem saída.** Os códigos
   `patient_plan_client_reconciliation_required` (2 ou mais leads com o mesmo WhatsApp, ou lead já
   ligado a outra conta), `checkout_gate_off`, `provider_*`, `dependent_conflict`,
   `terms_conflict` e `identity_denied` caíam na mensagem genérica, sem link. Agora cada um tem
   texto próprio e o link "Falar com a equipe no WhatsApp". A retomada do pagamento passou a
   manter o código de negócio, como o checkout já fazia. Em produção hoje existe 1 telefone
   duplicado em 15 leads da MobiMedical. Com campanha, esse número cresce. A conciliação continua
   manual: a equipe vincula o lead certo.

3. **Link do WhatsApp (/entrada-clinica) terminava num beco.** O acesso inicial limitado
   acabava em "Não há acesso a prontuário, consultas ou pagamentos" e "Ir para o Portal" (login),
   e o cliente precisava refazer tudo para ver o plano e o PIX. Agora a tela final e a de link
   inválido levam a "Criar minha conta e escolher o plano" (`/login?cadastro=1`), com CPF e nome
   preenchidos (guardados por aba no `sessionStorage`, nunca na URL). A sessão limitada não é
   encerrada. O lead é ligado à conta pelo WhatsApp confirmado no código (`eva_patient_plan_scope`
   reaproveita o único lead com esse telefone). Com dois leads no mesmo telefone, cai no item 2.

## Corrigido neste PR

### Público

- `/planos`: o card Familiar mostra a pessoa adicional ("Até 2 pessoas adicionais, R$ 19,00 por mês
  cada"). O valor vem do catálogo e o texto só aparece quando o catálogo vende `FAMILY_PLUS_*`.
  Antes, esses planos eram descartados.
- `/planos`: as regras de pagamento incluem a desistência em 7 dias.
- `/termos` e `/privacidade`: o título agora é `h1` (antes não havia `h1`; no `/termos` em
  produção nenhum título era lido como heading). As páginas ganharam links para os planos e para
  o outro documento.
- A aba do navegador no host do paciente dizia "EVA | Ecossistema de Vendas Autônomas". Agora diz
  "Portal do paciente | MobiMedical".

### Cadastro, login, PIN e recuperação

- Telefone digitado com 0 na frente ("0 41 99234-5678") perdia o último dígito. O código ia para
  um número inexistente. Agora o 0 é ignorado. O cliente também passou a exigir o 9 na frente,
  como a mensagem já pedia.
- "Continuar" ficava cinza, sem explicação, até marcar o consentimento. Agora o botão fica ativo
  e diz o que falta.
- "Já tenho cadastro" apagava o CPF digitado. Agora o CPF é levado para o login.
- PIN recusado: o botão principal leva ao "Esqueci meu PIN" (código e PIN novo). Antes, o código
  só entrava no portal e o paciente continuava sem saber o PIN. A mensagem de PIN errado ficou
  curta e sem a data "17/10".
- Mensagem de PIN diferente nos dois campos: "Digite o mesmo PIN de 4 números nos dois campos".
  A anterior ("quatro números iguais") parecia pedir 1111.
- A regra do PIN cita também os PINs comuns que o sistema recusa (2580, 1357).
- O primeiro acesso por link do WhatsApp aceitava PIN trivial (1234). Agora aplica a mesma regra
  do login. Falha de rede nessa tela dizia "peça um novo link". Agora diz que o sistema está
  instável.
- Na tela do código, o "Reenviar código" mostra a contagem ("Reenviar código em 54s").
- O campo do código recebe o foco ao abrir e aceita colar a mensagem inteira do WhatsApp.
- Na tela do código, há um link "Trocou de número ou o código não chega? Fale com a equipe".
- O botão "Não consegue entrar? Iniciar ou retomar cadastro" vazava da tela em 375 px por causa do
  `whitespace-nowrap`. Agora quebra a linha.
- `/reset-password` abre direto no "Esqueci meu PIN".
- O retorno do WhatsApp num navegador bloqueado não cancela mais um login em andamento.
- Os botões "Tentar novamente" e "Confirmar novamente" da checagem de sessão têm 44 px e estilo.
- Os erros do login ficam ligados ao campo (`aria-invalid` e `aria-describedby`). Os formulários
  usam `noValidate`, então aparecem as mensagens em português, não o balão do navegador.

### Logado

- O Perfil tinha um formulário de PIN que quase sempre falhava ("já venceu") e não oferecia saída:
  o servidor só aceita PIN novo até 10 minutos depois de um código. Foi trocado por "Trocar PIN",
  que pede o código antes.
- O Perfil ganhou o bloco "Privacidade e seus dados", com o pedido de cópia ou exclusão
  (e-mail do encarregado, seção 11 da Política) e links para a Política e os Termos. Antes, depois
  do aceite, não havia nenhum caminho para eles.
- Meu plano: um erro de leitura mostrava só "Não foi possível conferir os planos". Agora há
  "Tentar novamente" e o link de WhatsApp. O cliente deixou de comparar a cobertura com o relógio
  do celular, o que derrubava a tela inteira quando a data do aparelho estava errada.
- Financeiro: propostas, contratos, faturas e a multa sumiam em silêncio quando a leitura falhava.
  Agora mostram o erro com "Tentar novamente".
- No cálculo do cancelamento, quando a conta falha, aparece o link para a equipe.
- Pessoa adicional (`FAMILY_PLUS_*`): as vagas 3 e 4 aparecem como "pessoa adicional 1/2". As
  vagas são descritas como "já incluídas na mensalidade", não mais "sem cobrança separada".
- O texto da troca de dependente mostra quantas trocas restam. O contador é atualizado depois de
  uma remoção. O botão "Remover" fica desativado durante a remoção, e o foco vai para "Manter".
- O CPF do dependente só pode ser salvo quando é válido.
- As datas de cobertura usam o fuso de São Paulo. No Acre e no Amazonas, a tela mostrava o dia
  anterior.
- O seletor de plano não começa mais num plano desativado.
- A desistência em 7 dias foi incluída no aviso de fidelidade (seletor e propostas).
- PIX: um QR code vencido some, a tela avisa e o "Pagar com PIX" (fatura Asaas) vira o botão
  principal. O aviso de "código copiado" é anunciado pelo leitor de tela. Cada "Pagar parcela N com
  PIX" tem nome próprio.
- Consultas: os status apareciam como códigos (`COMMIT_PENDING`, `REJECTED`). A data aparecia como
  `2026-10-27`. Agora aparecem em português e em dd/mm/aaaa. O texto "Resultado ambíguo: a EVA
  aguarda reconciliação" foi trocado por linguagem do paciente.
- "teste grátis" virou "consulta grátis" (mesmo termo da página pública). "Extrato da EVA" e
  "registrado na EVA" saíram da tela do paciente.
- O extrato agrupado por mês mostrava "Outubro De 2026". Agora mostra "Outubro de 2026".
- Financeiro em 375 px: um aviso com botão e link lado a lado alargava a grade e cortava todos os
  cartões em 13 px. Agora os itens ficam empilhados e a grade usa `minmax(0, 1fr)`.

## Pendências para o dono (não alteradas aqui)

- **Termos de Uso v1, §9:** a cláusula diz "Não há devolução do ciclo já pago" e só depois fala
  do arrependimento "sem multa". Ela não diz que, na desistência, o acesso termina na hora e o
  valor é devolvido, que é o que o servidor faz. Corrigir exige a v2 dos Termos (novo hash, nova
  migration de versão e novo aceite de todos), com o advogado. Sugestão de redação: "exceto no
  direito de arrependimento: em até 7 dias da ativação a pessoa física desiste sem multa, o acesso
  termina na data da desistência e os valores pagos são devolvidos integralmente".
- **Política de Privacidade v2, §8:** diz "PIN válido somente no navegador confiável", mas desde
  17/10 o PIN vale para a conta em qualquer aparelho. Corrigir também exige nova versão.
- **Texto do consentimento do cadastro** ("Portal MobiMedical/EVA"): ele é versionado
  (`portal-patient-registration-v1`), por isso não foi alterado. Quando houver a v2, tirar "EVA".
- **Bloqueio do portal após 15 minutos:** o portal bloqueia 15 minutos depois do login, mesmo com
  uso, e pede CPF e PIN de novo. Não afeta a consulta, que sai do portal para a LSX. Avaliar uma
  extensão por atividade (decisão de segurança).
- **Mudança de plano** (flag `eva.patient_plan_change`, desligada): a tela diz "o novo plano começa
  no próximo ciclo", mas a aplicação no ciclo seguinte ainda não existe (`20261023142000`). O botão
  também registra o pedido sem uma segunda confirmação do novo preço. Manter a flag desligada até
  isso existir.
- **Pessoa adicional, ativação pendente:** com `eva.patient_plan_family_extra_lsx` desligada, a
  pessoa adicional recebe `patient_extra_life_activation_pending`, e o titular não é avisado na tela
  (o contexto não traz esse dado). As duas flags devem ser ligadas juntas, como diz a migration
  `20261023142100`.
- **Catálogo público e flag da pessoa adicional:** `eva_patient_public_plan_catalog` não filtra
  `FAMILY_PLUS_*` pela flag `eva.patient_plan_family_extra`. Se as ofertas forem aprovadas antes
  de ligar a flag, `/planos` mostra o adicional, mas a compra é recusada. Aprovar as ofertas e ligar
  a flag no mesmo momento, ou fazer uma migration pequena depois.
- **Reembolso da desistência:** não há confirmação na tela quando o reembolso é feito. Pagamentos
  estornados não entram no extrato.
- **LGPD:** não existe exportação ou exclusão automática. O pedido vai por e-mail ao encarregado.

## Não coberto

- Envio real de código, cobrança PIX e consulta real. Isso é proibido em produção e o simulador
  não substitui a ida e volta pela LSX e pela Asaas.
- Leitor de tela real (NVDA/VoiceOver). A acessibilidade foi conferida pela estrutura (papéis,
  rótulos, foco, headings) e por testes.
- Homologação: o portal fixa `paciente.yattatecnologia.com` em lugares que o host de homologação
  não cobre (nota da sessão de homologação).
