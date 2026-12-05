# Migração do Super Gestor para o repositório EVA

O usuário direcionou a integração do código do Super Gestor ao repositório privado
`yattatecnologia/eva-disparador`, associado no GitHub à conta `ederson-junior`.

## Importação

- O Super Gestor fica isolado em `products/super-gestor/` e mantém seu próprio
  workspace pnpm, aplicação web, pacotes, migrations, Edge Functions e instruções.
- O conteúdo foi importado como subtree squash do commit
  `b6b405d9525523d54916dd3ccc03a900b7a8d1e7` do repositório
  [`yattatecnologia-stack/yatta-super-gestor`](https://github.com/yattatecnologia-stack/yatta-super-gestor).
- O metadata do subtree registra o commit de origem. O repositório de origem e seus
  PRs não são apagados nem alterados por esta importação.
- O PR #383 da EVA contém a ponte assinada de consulta CNPJ necessária para o
  autofill. Seus commits foram incorporados à branch candidata desta migração para
  que a revisão veja em conjunto a dependência e o aplicativo.

## Limites desta mudança

Esta migração organiza o código no mesmo repositório Git; não publica a aplicação,
não a monta na navegação principal da EVA, não aplica as migrations do Super Gestor
nem conecta o runtime dele ao banco de produção da EVA. A consulta assinada e suas
migrations de gateway ficam na raiz da EVA; o backend próprio do Super Gestor
permanece dentro do subprojeto até existir uma decisão revisada de banco e runtime.

Documentos de autoridade existentes ainda citam
`yattatecnologia-stack/eva-disparador` como fonte canônica de produção. A escolha
de `yattatecnologia/eva-disparador` nesta migração segue a instrução explícita do
usuário; reconciliar a autoridade operacional e de deploy permanece necessário
antes de qualquer publicação.

## Desenvolvimento e verificação

Execute comandos do Super Gestor a partir do subprojeto:

```bash
cd products/super-gestor
corepack pnpm install --frozen-lockfile
corepack pnpm verify
```

Um workflow próprio valida o subprojeto sem misturar seu lockfile ou testes com a
instalação da raiz EVA.
