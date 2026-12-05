# MobiMedical — Documentação técnica para licitação

Documentação técnica da plataforma de telemedicina **MobiMedical** (portal do paciente, cadastro com código
pelo WhatsApp, planos, PIX, ativação clínica na LSX e consulta por vídeo), preparada para avaliação,
homologação e assinatura por engenheiro de software em processos licitatórios (Lei 14.133/2021).

Escrita para engenheiro, legível por leigo: cada capítulo abre com um resumo simples e traz, no detalhe,
o caminho do arquivo no repositório que comprova cada afirmação. O que não pôde ser confirmado está
marcado como **"a confirmar"**; lacunas conhecidas aparecem sem maquiagem.

**Versão em página única (HTML navegável, funciona sem internet):** [mobimedical-documentacao-tecnica.html](mobimedical-documentacao-tecnica.html) ·
**PDF para impressão e assinatura:** [mobimedical-documentacao-tecnica.pdf](mobimedical-documentacao-tecnica.pdf)

## Capítulos

1. [Visão geral e escopo](./01-visao-geral-e-escopo.md) — o que é, para quem, o que está dentro e fora do escopo.
2. [Requisitos normativos](./02-requisitos-normativos.md) — o que licitações exigem (Lei 14.133, LGPD, CFM 2.314, ISO, e-MAG/WCAG, OWASP), com fontes.
3. [Arquitetura](./03-arquitetura.md) — diagramas C4 (contexto, contêineres, componentes) e decisões de projeto.
4. [Fluxos](./04-fluxos.md) — cadastro/OTP, login/PIN, contratação, PIX/baixa/ativação, consulta, cancelamento, suspensão.
5. [Modelo de dados](./05-modelo-de-dados.md) — diagrama e dicionário das tabelas da MobiMedical.
6. [Integrações](./06-integracoes.md) — Asaas, LSX e WhatsApp (UAZAPI): contratos, autenticação e tratamento de falhas.
7. [Segurança](./07-seguranca.md) — autenticação, RLS, segredos, criptografia, logs e checklist OWASP ASVS.
8. [LGPD](./08-lgpd.md) — bases legais, dados tratados, retenção, direitos do titular, DPO e incidentes.
9. [Infraestrutura e operação](./09-infraestrutura-e-operacao.md) — AWS, deploy, observabilidade, backup, RPO/RTO e continuidade.
10. [Qualidade e testes](./10-qualidade-e-testes.md) — estratégia, cobertura e evidências.
11. [Escalabilidade e capacidade](./11-escalabilidade-e-capacidade.md) — dimensionamento e estudo de carga (20× Almirante Tamandaré).
12. [Acessibilidade](./12-acessibilidade.md) — e-MAG 3.1 / WCAG 2.1 AA: o que existe e o que falta.
13. [SLA proposto](./13-sla-proposto.md) — disponibilidade, severidades, prazos, medição e glosas.
14. [Matriz de rastreabilidade](./14-matriz-de-rastreabilidade.md) — requisito × evidência × situação.
15. [Glossário](./15-glossario.md) — termos técnicos em linguagem simples.
16. [Termo de avaliação e homologação](./16-termo-de-avaliacao-e-homologacao.md) — para o engenheiro preencher e assinar.

## Como ler

| Tempo disponível | Leia                                                                                       |
| ---------------- | ------------------------------------------------------------------------------------------ |
| 10 minutos       | Capítulo 1, capítulo 14 (matriz) e o resumo no topo de cada capítulo.                      |
| 1 hora           | Capítulos 1, 3, 4, 7, 8, 13 e 14.                                                          |
| Avaliação formal | Todos, na ordem, preenchendo o [termo](./16-termo-de-avaliacao-e-homologacao.md) ao final. |

## Base desta documentação

- Código do repositório oficial `github.com/yattatecnologia/eva-disparador`, branch `main` em 23/10/2026.
- Catálogo do banco de produção (somente leitura): Postgres 17.6, projeto Supabase `cuzhggjtfamlhdvbzafj`, região `sa-east-1`.
- Cabeçalhos HTTP públicos dos hosts em produção, colhidos em 23/10/2026.
- Documentação interna em `docs/empresa/` (tecnologia, segurança e LGPD, integrações, bancos de dados) e auditoria do banco de 23/10/2026.
- Pesquisa normativa com fontes oficiais, listadas no [capítulo 2](./02-requisitos-normativos.md).

Nenhum segredo, senha, chave ou dado pessoal de paciente aparece nesta documentação; segredos são citados só pelo **nome** da variável.

## Versionamento

Esta pasta faz parte do repositório: toda alteração passa por _pull request_ e fica no histórico do Git.
O engenheiro deve registrar no [termo](./16-termo-de-avaliacao-e-homologacao.md) o commit desta documentação e o SHA da release avaliada.

| Versão | Data       | Alteração        |
| ------ | ---------- | ---------------- |
| 1.0    | 23/10/2026 | Primeira edição. |
