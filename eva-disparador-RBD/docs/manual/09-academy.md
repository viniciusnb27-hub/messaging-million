---
titulo: Academy
resumo: Treinamento e certificação dos vendedores e como ele vira produto da EVA.
icone: graduation
---

# Academy

O **Academy** é o treinamento dos vendedores e das franquias: trilhas por produto, aulas, provas, simulações e certificado. Desde 23/10/2026 ele é **produto da EVA** (código `ACADEMY`), interno, sem venda, cobrança ou comissão.

## O que existe hoje

- **Yatta Academy** (`academy.yattatecnologia.com`): o site do Academy no ar, na mesma VPS da EVA. Conteúdo da MobiMedical: **9 módulos, 37 aulas, 40 questões e 9 simulações**.
- **Academy na EVA** (`/academy` para quem aprende, `/produtos/academy` para quem administra (a rota antiga `/gestao/academy` redireciona para lá)): telas v11 com o cartão do Yatta Academy, matrículas e progresso.
- O **Guia do Vendedor** e o **Roteiro** são o treinamento obrigatório no roteiro de entrada de um vendedor ([Dinheiro e comissões](dinheiro-e-comissoes.md#franquias-e-revendas)).

```mermaid
flowchart LR
  V([Vendedor]) --> E[Entra na EVA]
  E --> S[Login único: ponte SSO]
  S --> A[Yatta Academy]
  A --> T[Trilha do produto]
  T --> P[Prova e simulação]
  P --> C([Certificado])
  C --> G[Gestão Academy vê o progresso]
```

## Como ele vira produto por empresa

- Cada módulo de treinamento pode pertencer a um **produto** (MobiMedical, MobiPedidos…) e a uma **empresa**; módulo sem empresa é do catálogo Yatta, para todos.
- A diretoria vê o progresso do time por produto (RPC `eva_academy_team_progress`).
- O login do vendedor passa da EVA para o Academy por uma **ponte de login único** (`academy-sso-handoff`), que fica desligada sem `ACADEMY_SSO_ENABLED=true` e um segredo compartilhado.

> [!ATENCAO]
> **Ponte de login do Academy ligada em 29/10/2026** (`ACADEMY_SSO_ENABLED`, com OK do dono, segundo o ESTADO-ATUAL). O segredo `EVA_SSO_SIGNING_SECRET` precisa ser igual nos dois lados; ao trocar um, troque o outro na mesma janela.

> [!PENDENTE]
> **Trava de liberação de leads por treinamento.** A política `eva_lead_release_policies` está vazia (desligada). Se for ligada em modo "enforce" sem configurar, o limite diário nasce **0** e **bloqueia todos os leads**. Decidir a regra antes de ligar.

> [!PENDENTE]
> O código do site do Academy está no GitHub, no repositório `yattatecnologia/yattaacademy` (branches `main`, último commit de 11/07, e `agent/eva-supabase-sso`, último commit de 01/08). **Falta provar que é igual ao que roda em produção:** comparar o código da VPS com o do repositório antes de qualquer mudança. Corrigir também o redirecionamento do login antigo, que manda para `0.0.0.0:3000`.

> [!PENDENTE]
> Vender o Academy para outras empresas (por tenant): preço, o que entra e quem dá suporte.
