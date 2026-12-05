# Design V2 do modo vendedor: "Eva Vende dentro da Eva"

Vale para `/vender*`, `/inbox` no modo vendedor, `/supervisao/*` e `/franquia/*`. A visão da Diretoria (`C_LEVEL_SPACES`, `executiveShellAccess`, busca "Procurar função", `/dashboard`, `/financeiro`) **não muda**: nenhuma frente altera o que a Diretoria vê, e os testes `c-level-shell-parity`, `c-level-header-search` e `diretoria-telas-pessoais` continuam valendo como estão.

Substitui a seção 8.1 e a paleta da seção 2 do `DESIGN-V1.md`. O resto do V1 (princípios, tipografia, estados, toque, componentes 8.2 a 8.6) continua valendo, com os ajustes da seção 3 abaixo.

## 1. O que estava errado e a decisão

O `SellerShell` do V1 é `fixed inset-0 z-[45]`: cobre o `AppLayout` inteiro. Com isso o vendedor perde o logo da Eva, a sidebar escura, o chip do papel, o "Atuar como", o sino de avisos, o avatar, o alternador de tema, o botão **Sair**, o atalho "Pular para o conteúdo", o `PageErrorBoundary` e o caminho de volta para Minha Unidade e Supervisão. A tela parece "sem estilo" porque a identidade da Eva está toda na casca que foi escondida.

**Decisão:** o modo vendedor passa a viver **dentro** do `AppLayout`, como a franquia já vive. A sidebar da Eva continua sendo a navegação principal (ela já recebe Hoje, Conversas, Carteira, Vendas e Academy pelo registro de superfícies). O que o V1 tinha de bom (fila do dia, uma ação por cartão, atendimentos abertos, paleta `Ctrl+K`, folha de baixo, três passos) fica, agora com a cara da Eva: ciano de marca, raio generoso, superfície clara com borda fina, Montserrat, aurora de fundo.

Resultado: nada de casca paralela. Um vendedor, um supervisor ou um gestor de franquia troca de espaço pelo mesmo menu e pelo mesmo "Atuar como", e sai da conta pelo mesmo botão.

## 2. Arquitetura da casca

### 2.1 `VenderWorkspaceShell` (substitui o `SellerShell` nas rotas)

Componente em `src/components/eva/vender/VenderWorkspaceShell.tsx`. Renderiza **dentro** do `<main>` do `AppLayout`. Não tem sidebar, não tem barra inferior, não tem cabeçalho próprio. Tem só:

1. **Faixa de contexto** (topo da página, não fixa): à esquerda o sobretítulo `Eva Vende` em `text-xs uppercase tracking-wide text-muted-foreground` e o nome da tela (`PageHeader` da Eva, `title` em `text-2xl`/`lg:text-3xl font-semibold`); à direita, no desktop, o botão primário **Nova venda** (`Button` padrão da Eva) e o botão de ícone **Buscar** (`Ctrl+K`, 44 px, `variant="ghost"`). No celular a faixa mostra só o título; Nova venda vira o botão flutuante (§3.6) e a busca fica no cabeçalho da Eva quando houver slot, senão no botão flutuante secundário.
2. **Atendimentos abertos** (`OpenLeadsBar`): logo abaixo da faixa, rolagem horizontal, `rounded-full` por pílula, sem borda de página. Some quando não há pin.
3. **Conteúdo** da página.
4. `CommandPalette` montada uma vez.

Props: `title`, `eyebrow?` (padrão "Eva Vende"), `description?`, `actions?` (extra, ao lado de Nova venda), `fullHeight?` (cockpit) e `children`. O `SellerShell` antigo fica no repositório só para o catálogo (`DesignSystemV11Page`) com o texto "casca do V1, substituída no V2", ou é removido do catálogo junto com o teste `eva-vender-seller-shell.test.tsx`, que é reescrito para o `VenderWorkspaceShell`.

### 2.2 Altura cheia (cockpit do lead e Conversas)

O `<main>` do `AppLayout` tem `px-4 py-7 pb-[calc(6.75rem+env(safe-area-inset-bottom))] sm:px-6 lg:px-8 lg:py-8 lg:pb-9` e altura mínima `calc(100svh-4rem)` (`lg: calc(100svh-78px)`). Com `fullHeight`, o shell cancela esse respiro com margens negativas iguais e ocupa `h-[calc(100svh-4rem-5.5rem-env(safe-area-inset-bottom))]` no celular (barra inferior da Eva) e `lg:h-[calc(100svh-78px)]` no desktop, com `overflow-hidden`; a rolagem fica dentro das colunas do cockpit. A barra de ação fixa do cockpit fica acima da barra inferior da Eva no celular (`bottom-[calc(4.5rem+env(safe-area-inset-bottom))]`), nunca sobre ela.

### 2.3 Menu e contexto

- Registro de superfícies ganha `seller.field` (`/vender/campo`, rótulo "Campo", ícone `MapPinned`, flags `eva.vender_v1` e `eva.vender_campo`, experiência `seller`, prioridade logo depois de Vendas). Assim Campo aparece na sidebar e na gaveta "Mais" da Eva, no celular e no desktop, sem casca própria.
- `isVenderModeActive(context, activeContext)` passa a exigir `activeContext === "seller"` (ou nulo quando a pessoa só tem o papel de vendedor). Quem está em "Atuar como Supervisor" abre `/inbox` e `/crm/meu-dia` nas telas de supervisor, não no modo vendedor. `VenderInboxShell` e `VenderFlagRedirect` leem o contexto ativo do mesmo lugar do `AppLayout` (`getStoredEvaWorkContext` + `getDefaultEvaWorkContext`).
- Home por perfil: com `eva.vender_v1` ligada, o contexto vendedor abre em `/vender`; com `eva.vender_campo` e `work_mode = field`, em `/vender/campo`. Supervisor e gestor de franquia não mudam.
- Ordem da sidebar no contexto vendedor: Hoje, Conversas, Carteira, Vendas, Campo (flag), Academy; depois os itens que `aplicarMenuPorPerfil` já injeta (Minha Unidade para quem é gestor da franquia). Os 4 primeiros vão para a barra inferior do celular, como já faz `getMobileBottomEvaNavItems`.

### 2.4 Supervisor e franquia

- **Supervisor** ganha `SupervisorWorkspaceShell` (`src/components/eva/SupervisorWorkspaceShell.tsx`), um `DomainWorkspaceShell` com rótulo "Espaço da supervisão" e itens Visão geral, Trabalho, Equipe, Clientes, Vendas, Resultados e Academy (as superfícies `supervisor.*` do registro). As páginas de `src/lib/eva/supervisor-routes.tsx` passam a ser envolvidas por ele, como a franquia é pelo `FranchiseWorkspaceShell`. Nada muda nas páginas em si.
- **Franquia** continua no `FranchiseWorkspaceShell`. O que muda é o `DomainWorkspaceShell`, compartilhado pelos dois (§3.7).
- `CrmWorkspaceShell` e a regra `isTelaPessoalDeVendedor` da Diretoria não mudam.

## 3. Linguagem visual V2

### 3.1 Cor: os tokens do vendedor viram apelidos dos tokens da Eva

Em `src/styles.css`, nos dois temas, `--eva-v-*` passa a apontar para a marca:

| Token                       | Valor novo (`:root` e `.light`)                        | Observação                                  |
| --------------------------- | ------------------------------------------------------ | ------------------------------------------- |
| `--eva-v-surface`           | `var(--background)`                                    | A página em si é pintada pelo `AppLayout`   |
| `--eva-v-surface-raised`    | `var(--card)`                                          | Cartão, folha, pílula                       |
| `--eva-v-surface-sunken`    | `var(--muted)`                                         | Campo de busca, trilho, área de mensagem    |
| `--eva-v-border`            | `var(--eva-surface-border)`                            | Borda fina da Eva                           |
| `--eva-v-action`            | `var(--primary)`                                       | Ciano da Eva, passa AA nos dois temas       |
| `--eva-v-action-foreground` | `var(--primary-foreground)`                            |                                             |
| `--eva-v-action-soft`       | `color-mix(in oklab, var(--primary) 14%, transparent)` | Chip selecionado, item ativo                |
| `--eva-v-product-*`         | mantidos                                               | Continuam só como marcador (ponto ou barra) |

Com isso todos os componentes de `src/components/eva/vender/` trocam de pele de uma vez, em claro e escuro, e o anel de foco vira o da Eva. Nenhuma classe nova de cor; o `bun run padrao` continua passando.

### 3.2 Superfície e raio

- Cartão: `rounded-[1.35rem]` (o `--radius` da Eva), `bg-card`, borda `border-eva-v-border`, sem sombra em repouso. No `hover` e no foco do cartão-link: `border-primary/35` e `shadow-[var(--eva-shadow-raised)]`, transição de 150 ms.
- O cartão **principal** de cada fila (o primeiro, o que pede ação agora) ganha `eva-panel-soft` (superfície da Eva com leve translucidez) para se destacar sem cor.
- Folha de baixo: `rounded-t-[1.75rem]`, alça de 36×4 px. Diálogo no desktop: `rounded-[1.75rem]`.
- Botão e campo: os componentes `Button` e `Input` da Eva, sem redefinir raio.
- Nada de `GlassCard` com `backdrop-blur` dentro das filas (custa no celular). Blur só onde a Eva já usa: cabeçalho e sidebar.

### 3.3 "Ritmo do dia" (topo da tela Hoje)

Troca a linha de texto "Meta do mês 0,0% …" por um bloco que responde "como está o meu dia" em um olhar, no estilo dos cartões de indicador da Eva, mas compacto:

- Saudação: "Olá, Juliana" (primeiro nome do perfil) em `text-2xl font-semibold`, com a data por extenso em `text-sm text-muted-foreground` ("sábado, 8 de novembro").
- Três pílulas de indicador lado a lado (`grid-cols-3`, empilham em 1 coluna abaixo de 640 px), cada uma em `rounded-[1.35rem] border bg-card px-4 py-3`:
  1. **Meta do mês**: valor vendido e meta, com barra de progresso de 4 px `rounded-full` (`bg-eva-v-action-soft` com preenchimento `bg-primary`), percentual em `tabular-nums`. Sem meta definida: "Meta ainda não definida pela supervisão".
  2. **Comissão prevista**: valor em `text-2xl font-semibold tabular-nums`, apoio "no mês".
  3. **Atendimentos agora**: soma de Transferidos pela IA + Para agora + Pós-venda, com apoio "X atrasados" em `text-warning` quando houver (ícone de relógio).
- Sem gráfico, sem ranking, sem comparação com colegas (o V1 já decidiu que ranking fica opcional em Vendas).

### 3.4 Filas: só o que precisa de olho fica aberto

- Fila **com itens**: aberta, título `text-base font-semibold`, contador em pílula `rounded-full bg-eva-v-action-soft text-foreground tabular-nums`, selo "N atrasada(s)" em `eva-tone-warning` com ícone quando houver.
- Fila **vazia**: recolhe numa linha de 44 px: ícone `CircleCheck` em `text-success`, título em `text-sm font-medium`, apoio "Nada pendente" em `text-muted-foreground`. Sem caixa tracejada. Um toque abre e mostra o `EmptyState` com o próximo passo, como no V1.
- "Esfriando" vem recolhida por padrão mesmo com itens (é a fila de menor urgência) e mostra o contador.
- Ordem fixa: Transferidos pela IA, Para agora, Pós-venda, Esfriando.

### 3.5 Cartão de lead

- Avatar de iniciais de 40 px (`rounded-full bg-eva-v-action-soft text-foreground font-semibold`), como o avatar do cabeçalho da Eva, com um anel de 2 px na cor do produto (`ring-2 ring-eva-v-product-*`) no lugar do ponto de 8 px. O produto também aparece em texto no apoio quando a pessoa vende mais de um.
- Nome `text-[15px] font-semibold`, prazo à direita em `tabular-nums` (`text-warning` com relógio quando vencido).
- Motivo em até 2 linhas `text-[13px] text-muted-foreground`.
- Ação principal: `Button` padrão da Eva (ciano), 44 px, verbo do `primaryAction`. Secundárias no menu "…" (`variant="ghost"`, 44 px, `aria-label="Mais ações para {nome}"`).
- Largura: o cartão ocupa a largura da fila; a fila tem `max-w-[880px]` centralizada no desktop (nada de cartão com metade da largura).

### 3.6 Nova venda

- Desktop (≥ 1024 px): botão primário na faixa de contexto, com atalho `N` indicado no `title`.
- Celular: botão flutuante de 56 px `rounded-full bg-primary text-primary-foreground shadow-[var(--eva-shadow-raised)]`, só ícone `Plus` com `aria-label="Nova venda"`, posicionado `right-4 bottom-[calc(5.5rem+env(safe-area-inset-bottom))]` (acima da barra inferior da Eva).

### 3.7 `DomainWorkspaceShell` no desktop (franquia e supervisão)

- O painel lateral do espaço ("Espaço da franquia", "Espaço da supervisão") fica `sticky top-[calc(78px+1rem)]`, `rounded-[1.35rem] border bg-card/80 p-3`, largura 232 px, e rola junto com a página.
- Item: 44 px, `rounded-[0.9rem]`, ícone 18 px, texto `text-sm`. Ativo: `bg-eva-v-action-soft font-semibold` com barra de 3 px `bg-primary` à esquerda e `aria-current="page"`. Hover: `bg-foreground/[0.04]`.
- Grupos com rótulo `text-xs uppercase tracking-wide text-muted-foreground` quando houver `group`.
- No celular continua a fita horizontal de chips, agora com `rounded-full` e o ativo em `bg-eva-v-action-soft`, sem a borda cheia de página.
- Comportamento (filtro por capacidade, flag, contexto e redirecionamento) não muda; o teste `domain-workspace-shell-active-route` segue como está.

### 3.8 Movimento, estados, acessibilidade

Igual ao V1 §5 e §6. Reforços: `aria-current="page"` em todo item ativo; `prefers-reduced-motion` desliga a transição do cartão; a barra de progresso da meta tem `role="progressbar"` com `aria-valuenow`.

## 4. Frentes e donos

| Frente | Entrega                                                                                                                                                                                                                                     | Arquivos                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | Modelo |
| ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------ |
| **A**  | Casca dentro da Eva: `VenderWorkspaceShell`, `VenderRoute` sem sobreposição, altura cheia do cockpit e do Inbox, `seller.field` no registro, `isVenderModeActive` com contexto ativo, home por perfil, catálogo, testes da casca reescritos | `src/components/eva/vender/VenderWorkspaceShell.tsx` (novo), `SellerShell.tsx` (só catálogo ou remoção), `src/lib/eva/v11/planned-routes.tsx` (bloco `VenderRoute`/`venderElement`/`VenderInboxShell`), `src/lib/eva/v11/module-access.ts`, `src/components/eva/vender/VenderFlagRedirect.tsx`, `src/lib/eva/role-surface-registry.ts`, `src/lib/eva/menu-por-perfil.ts` (home), `src/pages/v11/DesignSystemV11Page.tsx` (seção da casca), `tests/unit/eva-vender-seller-shell.test.tsx`, `eva-vender-mode-access.test.ts`, `eva-vender-shell-nav.test.ts`, `eva-role-surface-registry.test.ts` | Opus   |
| **B**  | Pele V2: tokens `--eva-v-*` como apelidos, raio e superfície dos cartões, "Ritmo do dia", filas recolhidas, cartão de lead com avatar e anel de produto, Nova venda no lugar certo, folha e diálogo com o raio da Eva                       | `src/styles.css` (só o bloco `--eva-v-*` nos dois temas), `src/components/eva/vender/{TodayQueue,LeadCard,BottomSheet,OpenLeadsBar,NextActionSheet,CommandPalette,NovaVendaSheet,ProductPicker,PlanPicker,ProposalPanel,ProposalTimeline,PaymentLive,ClienteTab,HealthDot}.tsx`, `src/components/eva/vender/campo/*`, `src/pages/v11/Vender{Hoje,Vendas,Clientes,Campo,Lead}V11Page.tsx` (visual e composição; sem mudar leitura de dados), `docs/vender/DESIGN-V1.md` (nota apontando para o V2), testes `tests/unit/vender-*` que quebrarem por texto ou classe                               | Sonnet |
| **C**  | Supervisor e franquia: `SupervisorWorkspaceShell`, páginas de supervisão envolvidas, `DomainWorkspaceShell` com o painel do §3.7                                                                                                            | `src/components/eva/SupervisorWorkspaceShell.tsx` (novo), `src/lib/eva/supervisor-routes.tsx`, `src/components/eva/DomainWorkspaceShell.tsx`, `src/components/eva/FranchiseWorkspaceShell.tsx` (só se precisar passar prop), testes `domain-workspace-shell-active-route`, `franquia-*`, novo teste da casca do supervisor                                                                                                                                                                                                                                                                      | Sonnet |

Regras das frentes: worktree próprio a partir de `feat/vender-shell-v2`; não tocar em `AppLayout.tsx`, `AppSidebar.tsx`, `nav.ts` (exceto se a A precisar de `aplicarVenderNoMenu` para o Campo), `CrmWorkspaceShell.tsx` nem em nada da Diretoria; cor só por token; texto em português; `bun run padrao`, `tsc`, prettier e os vitest da área antes do push; um push só, sem PR (a coordenação integra em `feat/vender-shell-v2` e abre um PR só). A frente A publica a assinatura do `VenderWorkspaceShell` primeiro (em até 1 hora), porque a B compõe as páginas sobre ela.

## 5. Como conferir

1. Como Juliana (vendedora + supervisora + gestora de franquia, flags ligadas só para ela): `/vender` abre dentro da Eva, com logo, chip "Vendedora", "Atuar como", sino, avatar e Sair. Trocar para "Supervisor" leva a `/supervisao` e `/inbox` deixa de usar o modo vendedor. "Minha Unidade" aparece no menu.
2. `/vender/:leadId` ocupa a altura toda sem barra dupla; a barra de ação fica acima da barra inferior no celular.
3. 375 px: sem rolagem lateral; barra inferior da Eva com Hoje, Conversas, Carteira, Vendas e Mais (Campo e Academy em Mais).
4. Tema claro e escuro: cartões, pílulas e foco com o ciano da Eva; contraste AA.
5. Diretoria: `/dashboard`, menu e busca iguais a antes (os três testes da Diretoria passam sem alteração).
6. `/supervisao` e `/franquia` com o painel lateral novo; chips no celular.
