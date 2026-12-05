# Padrão da Eva

Regra de ouro: **código novo segue este padrão; o legado fica como está até a limpeza (etapa 2) e só pode diminuir.**
As travas automáticas ficam em `scripts/padrao-eva-check.mjs` (roda no CI, job `quality_core_static`; local: `bun run padrao`).
O legado conhecido está em `scripts/padrao-eva-baseline.json`. Inventário e plano de limpeza: `docs/qualidade/inventario-fora-do-padrao.md`.

Marcas: **[trava]** = o CI recusa. **[revisão]** = o revisor confere no PR.

## 1. Telas

- **Só v11.** Tela nova vai em `src/pages/v11` (`<Nome>V11Page.tsx`). Se já existe v11, altere a v11; nunca crie uma segunda. [trava: arquivo novo em `src/pages` fora de `v11/`]
- **Rota e menu:** rota em `src/App.tsx` / `src/lib/eva/v11/planned-routes.tsx` / `modules.ts`; item de menu em `src/components/eva/nav.ts`. Toda função nova ganha lugar no **hub da Diretoria** e atalho no Cockpit. [revisão]
- **Layout do hub da Diretoria:** página com `PageHeader` (título, uma frase, ação principal), depois uma faixa de `MetricCard` (3 a 4 números), depois as seções em `GlassCard`. Filtros padronizados e sempre nesta ordem: empresa/produto, período, canal, dono, status. Os números vêm de fonte única e batem entre Cockpit, BI, Aquisição, Financeiro e CRM. [revisão]
- **Componentes:** use `src/components/ui` (shadcn) e `src/components/eva/primitives.tsx` (`GlassCard`, `StatusBadge`, `PageHeader`, `MetricCard`, `EmptyState`, `ErrorState`, `ResponsiveDataView`, `SectionTabs`). Não crie botão, cartão ou tabela próprios.
- **Cores:** só tokens de `src/styles.css` (`bg-primary`, `text-muted-foreground`, `bg-destructive`, `text-success`, `text-warning`, ...). Nada de `bg-red-500`, `text-white`, `#hex`, `rgb()`. Nada de `style={{ color/background... }}` com valor solto (só `var(--token)`). Cor nova = variável em `:root` e `.dark` (oklch) + registro em `@theme inline`. Status do cliente: `ClientStatusBadge` e `--eva-status-*`. [trava]
- **Design system v11:** cabeçalho, KPI, tabela que vira cartões no celular, filtros, selo de status, estados, confirmação e paginação ficam em `src/components/eva/ds` (catálogo em `/sistema/design-system`, só Diretoria). Tela nova usa esses blocos em vez de criar estilo próprio.
- **Espaçamento e tipografia:** escala do Tailwind (`gap-2/3/4/6`, `p-4`/`sm:p-6`), sem `px` solto. Fonte Montserrat (já global). Título de página `text-2xl font-semibold`; texto de apoio `text-sm text-muted-foreground`. Raios pelos tokens (`rounded-lg`, `rounded-2xl`).
- **Três estados, sempre:** carregando (`Skeleton`, nunca tela em branco), vazio (`EmptyState` com título e o que fazer a seguir) e erro (`ErrorState` ou `PartialDataNotice`, em português, com "Tentar novamente"; sem detalhe técnico para o usuário). Leitura incompleta do banco não pode derrubar a tela: use defaults defensivos (`data?.x ?? []`). [revisão + e2e do menu da Diretoria]
- **Responsivo:** começa no celular. Obrigatório funcionar em **375 px** e **1440 px**, sem rolagem horizontal; tabela vira cartões no celular (`ResponsiveDataView`); alvo de toque ≥ 44 px. O e2e roda nos dois tamanhos.
- **Acessibilidade:** todo campo com `<Label>`/`aria-label` (placeholder não conta); botão só com ícone tem `aria-label`; foco visível; contraste AA (os tokens já cumprem, por isso a regra das cores); estado nunca só por cor (ícone ou texto também); imagens com `alt` (decorativa: `alt=""`).

## 2. Dados (Supabase)

- **RPC:** `SECURITY INVOKER` por padrão. `SECURITY DEFINER` só com (a) comentário `-- SECURITY DEFINER (justificativa): ...`, (b) `set search_path`, (c) `revoke all on function ... from public` e `grant execute` só para quem precisa (`authenticated` com checagem de empresa, ou `service_role`). `anon` só com `-- padrao-eva: definer-anon <motivo>` e revisão humana. [trava, migrations >= 20261026300000]
- **Nomes:** `eva_<domínio>_<ação>` para funções (`eva_finance_receivable_list`), `eva_<domínio>_<coisa>` para tabelas. Schema `private` para o que o cliente não deve chamar. [trava para funções; fora do padrão com motivo: `-- padrao-eva: nome-livre <motivo>`]
- **RLS:** tabela nova nasce com RLS ligada; em `public`, com ao menos uma policy. Isolamento por empresa/franquia é área sensível (revisão humana). [trava]
- **Migrations:** só aditivas ou compensatórias, nome `<14 dígitos>_<nome_minusculo>.sql`, em faixa **crescente**: sempre maior que a maior do `main` (produção recusa versão menor). Faixas por frente estão no contrato da coordenação. Nunca `supabase db push` em produção. [trava: fora de ordem (exceto rename para a versão de produção listado em `docs/operations/migrations-mapa-versoes-prod-repo-20261105.json`, com o mesmo conteúdo), versão repetida, nome; `drop table/schema/column` e `truncate` só com `-- padrao-eva: destrutiva <motivo>`; `disable row level security` nunca]
- **Flags:** nome `eva.<domínio>_<funcao>` (minúsculas, `_`), nascem **OFF**, e a migration tem a linha `-- dono: <quem liga e desliga>`. WhatsApp, e-mail, ERP, Salvy, cobrança e fila ficam atrás de flag até o dono autorizar. [trava]
- **Dinheiro** em centavos (`*_cents`). **Datas:** "hoje" em `America/Sao_Paulo`, nunca `current_date` cru. [revisão]

## 3. Edge Functions e deploy

- Função nova ou alterada **só pelo repo + workflow**, com escopo de trem (`docs/eden/specs/eva-trem-N-...json`); nunca upload manual. Nunca apagar função remota "inesperada" (pode ser webhook).
- **Log em português natural, dizendo o que aconteceu**, nunca só um código. Todo log de falha tem três partes: `message` (frase completa: "Não consegui ativar o paciente na LSX porque o telefone cadastrado lá é diferente do confirmado na Eva"), `code` estável em inglês (`clinic_patient_adopt_phone_mismatch`) e `context` (ids e valores mascarados necessários para achar a causa). A resposta ao cliente não leva detalhe interno. [revisão; trava de log em português fica com a frente P1]
- **Sem segredo em log:** nunca registrar token, chave, `Authorization`, valor de `Deno.env`/`process.env`, CPF ou telefone completos. [trava: `console.*` com cara de segredo em `supabase/functions`]
- Dado de provedor externo entra como `unknown` e é validado com Zod na borda.
- Deploy, migration em produção e secrets só quando o dono pedir. CI verde não autoriza efeito externo. A autorização é sempre pedido do dono no chat, por trem e por ação; nunca permanente.

## 4. Código

- **TypeScript sem `any`.** Use `unknown` + Zod ou tipo explícito. `any` novo é recusado; o legado (baseline) só diminui. [trava]
- **Um lugar por regra.** Status do cliente: `eva_client_status`. Comissão e repasse: só no SQL (o TS só formata). Preço e plano: tabela de planos. Não recalcule em TS o que o banco já calcula. [revisão]
- **Chamadas ao banco** passam pelos helpers de `src/lib/eva` / `src/integrations/supabase`; não crie mais um wrapper `rpc<T>`.
- **Idioma (decisão do dono).** Tudo que o usuário vê é **português do Brasil**: telas, botões, mensagens, e-mails, WhatsApp, documentação de negócio, nomes de status e menus. Nada em inglês quando houver bom equivalente: "painel" (não dashboard), "pagamento" (não checkout), "Diretoria" (nunca "C-Level"), "Em breve", "Tentar novamente", "Salvar", "Cancelar". Termos de mercado aceitos: PIX, WhatsApp, CPF, CNPJ, e-mail, online, login (como verbo de tela use "Entrar"), app, QR Code, Asaas, LSX. Nada de `lorem ipsum`, nome de tabela, UUID ou código técnico para o usuário. Datas e moeda no formato brasileiro (`R$ 1.234,56`, `dd/mm/aaaa`). [trava: palavra inglesa da lista em JSX, rótulos e toast (texto com acento é ignorado), C-Level, lorem ipsum, coming soon]
- **Código em inglês, padrão de mercado:** variáveis, funções, tipos, tabelas, colunas, flags e códigos de motivo novos em inglês. Mensagens de commit e documentação técnica podem ser em português.
- **Camadas (rumo à v2 na AWS, ver `docs/arquitetura/eva-v2-arquitetura-alvo.md`):** regra de negócio fora das telas (tela só apresenta; regra vai para `src/lib/eva/<domínio>` ou para o banco); **um adaptador por provedor** (Asaas, LSX, UAZAPI, Salvy) com contrato tipado, sem chamar o provedor direto de tela ou de edge de domínio; lógica pura e testável sem banco (injete o cliente); eventos de domínio com nomes canônicos (`eva_event_ledger`); não amarre ao Supabase o que não precisa (só o adaptador de dados fala com `supabase-js`).
- Código morto sai no mesmo PR que o deixa sem uso. Não crie workflow, script "once", doc de cápsula/recibo ou pasta nova sem pedido do dono.

## 5. Pull request

- Uma frente = uma branch, só com os arquivos da frente; um PR de trem e um CI por trem (a coordenação junta as frentes).
- Testes junto: unidade para regra, pgTAP para policy/RPC, e2e quando muda tela da Diretoria (375 e 1440 px).
- **Teste do trem:** se o PR tem migration ou edge, entra no escopo de um trem e o teste do trem (PR156) cobre o conjunto; teste de domínio isolado não substitui.
- Descrição em português, curta: o que muda, o que não muda, áreas sensíveis (login, portal, financeiro/Asaas, tenant/RLS, deploy) marcadas para revisão humana, e se há migration/flag/edge.
- Rodar antes: `bun run format:check`, `bun run typecheck`, `bun run lint`, `bun run padrao` e os testes da área. O resultado local não substitui o CI.

## Exceções e baseline

- Precisa de uma exceção? Peça no PR; se aprovada, vira linha na baseline com motivo no PR (nunca esconda com ignore/disable).
- A baseline **não pode crescer**: se o legado diminuiu, rode `node scripts/padrao-eva-check.mjs --atualizar` e commite o ganho.
- Regras de migration valem a partir da versão `20261026300000`; as anteriores são legado.
