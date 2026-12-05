# Documentação da empresa — Grupo Yatta / Eva

Esta pasta explica **como a empresa funciona e como a Eva é operada**, para que uma pessoa de TI, do financeiro ou da diretoria (portal EVA Flow) consiga tocar o negócio **sem depender do dono**. O texto é escrito para quem não programa; os detalhes técnicos ficam em apêndices marcados.

Tudo o que está aqui foi conferido no código do repositório `YattaTecnologiaTI/eva-disparador` (branch `main`) e nos relatórios de QA, auditoria e treinamento de outubro de 2026. O que não pôde ser confirmado está marcado como **"a confirmar com o dono"**. Nenhum documento contém senha, chave, token ou dado pessoal de cliente.

Dentro do CRM, esta documentação abre em **Sistema EVA → Documentação** (`/documentacao`). No GitHub, fica em `docs/empresa/`.

## Comece por aqui

| Se você é...                | Leia primeiro                                                                                                             |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Diretoria (EVA Flow)        | [Visão geral](visao-geral.md) → [Regras comerciais](regras-comerciais.md) → [Financeiro](financeiro.md)                   |
| Financeiro                  | [Produtos e preços](produtos-e-precos.md) → [Comissões e franquia](comissoes-e-franquia.md) → [Financeiro](financeiro.md) |
| TI / operação               | [Tecnologia](tecnologia.md) → [Operação diária](operacao-diaria.md) → [Segurança e LGPD](seguranca-e-lgpd.md)             |
| Quem vai treinar vendedores | [Fluxos](fluxos.md) → [Regras comerciais](regras-comerciais.md) → [Comissões e franquia](comissoes-e-franquia.md)         |

## Índice

1. [Visão geral](visao-geral.md) — o Grupo Yatta, as empresas, os produtos e a missão: a Eva vende sozinha, pessoas cuidam do B2B.
2. [Produtos e preços](produtos-e-precos.md) — planos, valores, o que o cliente recebe, cortesia para a equipe.
3. [Regras comerciais](regras-comerciais.md) — fidelidade, multa, arrependimento, cancelamento, pós-pago, o que o vendedor nunca faz.
   - [Parecer: arrependimento de 7 dias](parecer-arrependimento-7-dias.md) — o que o sistema faz na desistência, o risco de desligá-la e as opções, para o advogado.
   - [Status do cliente](status-do-cliente.md) — degustação, cortesia, pagante, dependente, inadimplente, suspenso e cancelado.
   - [Dono e meio do lead](dono-e-meio-do-lead.md) — canais, Eva ou vendedor, repasse à franquia, comissão e centro de custo.
   - [Captação por anúncio, landing page e site](captacao-por-anuncio.md) — do anúncio ao pagamento e a abordagem da Eva.
   - [Cadastro da Eva na LSX](cadastro-eva-lsx.md) — a Eva como fonte de nome, e-mail, telefone e status.
4. [Comissões e franquia](comissoes-e-franquia.md) — comissão MEI e CLT, participação de 30% da franquia, exemplos com conta feita.
5. [Fluxos](fluxos.md) — do lead ao pagamento e à ativação, com diagramas; B2B, cancelamento e ciclo de vida do chip.
6. [Operação diária](operacao-diaria.md) — o que conferir todo dia e os passo a passos (onboarding, cortesia, chip caído, cliente que não entra).
7. [Financeiro](financeiro.md) — como o dinheiro anda (Asaas → Eva → extratos), valores de referência, conciliação, relatórios.
8. [Tecnologia](tecnologia.md) — arquitetura, ambientes, como sai uma versão, onde ficam os segredos, backups, monitoramento, acessos.
   - [Bancos de dados](bancos-de-dados.md) — projetos Supabase e bancos da VPS, custos, capacidade para 60 mil clientes e o que só o dono decide.
   - [Homologação](homologacao.md) — o banco único de homologação com dados fictícios: como montar, publicar, entrar e o que desativar depois.
   - [Reconciliação de migrations](reconciliacao-migrations.md) — o que o histórico do repo e o da produção têm de diferente e o que falta trazer.
   - [Academy](academy-integracao.md) — o Academy como produto da EVA: o que existe, como unificar, vender por tenant e o que só o dono decide.
   - [Auditoria do banco (23/10)](auditoria-banco-20261023.md) — segurança, desempenho, código morto e economia do banco de produção, com lista priorizada.
9. [Segurança e LGPD](seguranca-e-lgpd.md) — papéis e permissões, classificação dos dados, DPO, consentimentos, transferência internacional, incidentes.
10. [Glossário](glossario.md) — Eva, Éden, Cofre, LSX, UAZAPI, Salvy, revenda, PA, cortesia e outros termos.
11. [Contatos e fornecedores](contatos-e-fornecedores.md) — fornecedores, painéis e quem cuida de cada relação (sem credenciais).
12. [Integrações](integracoes.md) — cada serviço externo (Asaas, WhatsApp, Salvy, LSX, Resend, LLM e os demais): estado real, credencial, decisão e o que só o dono faz.
13. [Meta Ads (Facebook e Instagram)](meta-ads.md) — como ligar as campanhas da Meta à Eva: app, usuário do sistema, token, segredos e limites de orçamento.
14. [Release da manhã (22/10)](release-manha-20261022.md) — ordem de merge e deploy de 22/10/2026, conferências e o que ficou para depois.
15. [Cruzeiro Life: perguntas em aberto](cruzeiro-life-pendencias.md) — o que a Luto Cruzeiro do Sul ainda precisa responder, por prioridade, com a sugestão segura de cada uma (sem as regras de preço).

## Como manter

- Um fato novo ou uma regra que mudou: altere o arquivo certo e abra um PR pequeno. A pasta é parte do repositório, então toda mudança fica no histórico.
- Regra decidida pelo dono que ainda não está no sistema: escreva como "decisão do dono em DD/MM/AAAA" e aponte onde o sistema ainda não a aplica.
- Dúvida sem resposta: deixe "a confirmar com o dono" em vez de inventar.
- Segredos (chaves, tokens, senhas) nunca entram aqui; só o **nome** da variável e **onde** ela mora.

Última revisão geral: 18/10/2026.
