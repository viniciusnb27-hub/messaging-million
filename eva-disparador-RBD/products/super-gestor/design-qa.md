# Design QA — Cruzeiro Life

## Comparação

- Fonte visual: `/Users/edersonromualdodacostajunior/.codex/generated_images/01a0c046-115c-7923-8b7f-ba925a383fd5/exec-520c2b14-2a52-4886-84c3-c9eb78f2cf64.png`.
- Fonte: 1487 × 1058 px.
- Implementação: In-app Browser, aba 7, `http://127.0.0.1:5173/`.
- Estado comparado: dashboard de demonstração, desktop, navegação de Operação aberta e grupos Gestão/Patrimônio recolhidos.
- Implementação renderizada: captura produzida pelo navegador em 22/09/2026 durante esta validação. A viewport do navegador não foi forçada para a mesma densidade da imagem gerada; a comparação considerou a área do aplicativo, sem chrome do navegador.

## Evidência e interações verificadas

- A página inicial renderizou o shell, a navegação, a ação `Cadastrar cliente`, indicadores, fila de atenção e últimos cadastros.
- A rota `/clientes/novo` abriu pelo CTA e mostrou os campos obrigatórios nome, CPF, telefone, vendedor e origem, além das seções opcionais.
- O cabeçalho de Gestão e Patrimônio ficou recolhido por padrão e é exposto como botão com `aria-expanded`.
- Não houve falha de layout visível na página inicial ou no formulário de cadastro na inspeção pelo navegador.

## Histórico de correção

### Primeira comparação

- [P1] A faixa de homologação dentro do dashboard criava uma região extra que afastava indicadores e listas da hierarquia definida no mock.
  - Correção: removida da página inicial; o ambiente continua identificado no topo e no rodapé da navegação.
- [P1] Gestão e Patrimônio estavam sempre expandidos e faziam a barra lateral ficar mais densa que a referência.
  - Correção: os dois grupos passaram a iniciar recolhidos, com controle acessível; Operação permanece aberta.

### Comparação final

Nenhuma diferença P0, P1 ou P2 restante foi encontrada para a página inicial em desktop. A diferença entre contagens artificiais da implementação e os números do mock é intencional: o mock define hierarquia, não dados de negócio.

## Superfícies de fidelidade

- Tipografia: Inter/sistema, pesos fortes para título e métricas, metadados compactos; hierarquia compatível com a referência.
- Espaçamento e layout: shell lateral escuro, área clara, cabeçalho, CTA à direita, métricas em três colunas e tabelas em sequência preservados.
- Cores e tokens: navy, azul índigo, fundo cinza-azulado, branco e estados semânticos usam os tokens do projeto.
- Imagens e ícones: o mock não possui imagens de conteúdo; foram usados somente ícones da biblioteca existente. Não há placeholder visual nem arte improvisada.
- Texto: nomes, estados e demonstração foram adaptados ao domínio Cruzeiro Life sem afirmar cobrança, integração clínica ou acesso real.

## Lacunas de verificação

- O mock fonte é desktop; as rotas tablet e mobile exigem uma rodada própria de captura em viewport reduzida.
- A validação visual cobre a dashboard e o início do fluxo de cadastro. Contratos, equipe, telemedicina e financeiro foram validados por lint, tipos, testes e build, mas não comparados com uma referência visual específica porque o mock aprovado é somente da dashboard.

final result: passed
