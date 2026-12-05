# Design QA — Centro de Comando Financeiro

## Evidências

- Fonte visual: `/Users/edersonromualdodacostajunior/.codex/generated_images/019ffddb-a740-7960-9c9f-9c7dd14b5b2e/exec-805cbf59-ca58-4023-802d-f9742b55db25.png`
- Implementação desktop: `/private/tmp/eva-finance-command-center-option1/finance-command-center-implementation.png`
- Implementação mobile: `/private/tmp/eva-finance-command-center-option1/finance-command-center-mobile-320.png`
- Comparação conjunta: `/private/tmp/eva-finance-command-center-option1/finance-command-center-comparison.png`
- Fonte: 1487 × 1058 px.
- Captura desktop: 1280 × 720 px, viewport CSS 1280 × 720, densidade capturada 1×.
- A captura desktop usa normalização visual de 0,5 apenas no harness de QA para mostrar a página
  inteira no mesmo quadro; o layout responsivo continua calculado no viewport desktop.
- Captura mobile: iframe CSS 320 × 900 dentro do viewport de captura 1280 × 720.
- Estado: C-Level, MobiMedical sintética, 30 dias, todas as unidades, dados financeiros positivos.

## Comparação de visão completa

A implementação preserva a linguagem central da referência: fundo azul-marinho, navegação
financeira dedicada, destaque ciano, cabeçalho com empresa/papel, filtros de horizonte/unidade,
KPIs, análise principal, tabela de composição e trilha lateral de alertas. A densidade, hierarquia e
ordem de leitura permanecem equivalentes, usando os tokens e componentes reais da EVA.

Há duas diferenças intencionais de produto: o contrato atual `eva_cash_forecast` fornece somente
agregados, não uma série diária nem movimentos datados. A implementação usa um gráfico de
composição e uma tabela reconciliável, e não inventa saldo atual, data crítica ou transações. A curva
temporal e a lista de próximos movimentos ficam condicionadas a um read model futuro próprio.

## Regiões focadas

- **Cabeçalho e filtros:** título, contexto, horizonte e unidade são legíveis e preservados na URL.
- **Navegação:** o rail desktop e a trilha mobile usam os mesmos gates capability + flag; a rota
  ativa é inequívoca.
- **KPIs:** quatro indicadores correspondem exatamente aos agregados existentes; não há valor
  fictício para o quinto indicador da referência.
- **Análise:** gráfico, tabela e alertas compartilham os mesmos valores e horizonte.
- **Mobile 320 px:** título, badges, filtros e primeiro KPI não apresentam overflow horizontal; a
  navegação contextual é rolável.

## Superfícies de fidelidade

- **Fontes e tipografia:** família e pesos do design system EVA; hierarquia de título, rótulo e valor
  equivalente à referência; sem rótulos técnicos em inglês.
- **Espaçamento e ritmo:** rail, conteúdo, filtros, quatro KPIs, painel principal e alertas seguem uma
  grade consistente; raios e bordas usam tokens existentes.
- **Cores e tokens:** fundo, foreground, bordas e estados usam tokens EVA. Entradas usam ciano,
  pagar laranja, dívida violeta e projeção verde.
- **Imagens e ícones:** a referência não exige fotografia ou ilustração. Os ícones vêm da biblioteca
  já adotada pelo produto; não há placeholder, emoji ou desenho manual.
- **Copy:** português operacional, sem nomes crus de coluna, UUID, RPC, provider ou termos de
  engenharia visíveis.

## Interações e execução

- Horizonte alterado de 30 para 7 dias.
- Escopo alterado de todas as unidades para a unidade principal.
- URL final preservou `period=2026-08` e atualizou `dias=7&unidade=principal`.
- Os links do workspace preservaram `period`, `dias` e `unidade`.
- A aba limpa não apresentou erro de execução no console; somente avisos futuros do React Router
  no harness local.

## Histórico de correções

### Iteração 1

- **[P1] Barra de entradas sem cor visível.** A primeira barra aparecia preta sobre o fundo escuro
  porque a variável de cor do gráfico não era resolvida no SVG.
- **Correção:** a série de entradas passou a usar o ciano explícito da paleta financeira.
- **Evidência pós-correção:** `finance-command-center-implementation.png` mostra as quatro séries
  distintas e legíveis.

### Iteração 2

- **[P2] Repetição de horizonte e escopo no mobile.** Os mesmos dados apareciam nos badges do
  cabeçalho e no painel de filtros, consumindo altura antes dos indicadores em 320 px.
- **Correção:** o cabeçalho ficou focado em título, descrição e atualização; horizonte e unidade
  permanecem somente no painel interativo que controla esses valores.
- **Evidência pós-correção:** `finance-command-center-mobile-320.png` mostra o primeiro KPI mais
  cedo, sem repetição nem perda de contexto.

### Iteração 3

- Não foram encontrados P0, P1 ou P2 acionáveis após as correções.
- As diferenças de série temporal, saldo atual, data crítica e movimentos foram classificadas como
  limites intencionais do contrato de dados, não como substituições visuais aceitáveis por dados
  fictícios.

## Follow-up polish

- **P3:** quando existir série temporal autorizada, substituir a composição em barras pela curva de
  30 dias e adicionar movimentos reconciliáveis, mantendo esta composição como resumo.
- **P3:** adicionar saldo atual e mínimo projetado somente após contratos server-side próprios.

final result: passed
