# EVA Flow: GestorFlow e Eva numa plataforma só

Data: 22/10/2026. Base: `main` em `f369f099`. Só documento: nada foi aplicado em banco, nada foi
publicado.

Decisões do dono em 22/10 que este plano segue:

- O GestorFlow (antigo Super Gestor) entra na Eva como **plataforma única**, não como produto
  separado.
- O portal da diretoria da Eva (antes "C-Level") passa a se chamar **EVA Flow**.
- O Portfólio tem 4 produtos: MobiMedical, MobiPedidos, FreeMobi e Cruzeiro Life.
- Celomar é **cliente**, não produto.
- Sai o seletor de empresa (#661).

O detalhe técnico do banco está em `gestorflow-portabilidade.md` (PR #601). Este texto diz o que
fica, o que sai e em que ordem.

## 1. Resumo em 1 minuto

- **Um banco, um login, um painel.** O GestorFlow passa a morar no banco da Eva (schema `gestor`),
  as pessoas entram com a mesma conta e a Yatta administra tudo pelo **EVA Flow**.
- **O cliente continua com o sistema dele.** O Celomar abre `gestao.celomarautomoveis.com` e a
  Cruzeiro Life abre o sistema do Luto, cada um com sua marca. Por trás é o mesmo banco da Eva.
- **No EVA Flow, o GestorFlow é uma área da plataforma** (menu Sistema EVA → GestorFlow), não um
  card do Portfólio. Celomar e Luto aparecem em Produtos → Clientes e instâncias.
- **Onde a Eva já tem a peça, fica a da Eva.** Login, registro de clientes, liga/desliga, modo
  suporte, contas Asaas, envio de WhatsApp e e-mail e BI ficam com a Eva. O GestorFlow fica com o que
  é do negócio do cliente (veículos, recebíveis, plano funerário, régua de cobrança dos clientes
  dele).
- **Nada vai para produção** antes da reconciliação de migrations (Fase 0, #611).

## 2. O que é a "melhor versão unificada"

Três camadas, cada uma com um dono só:

| Camada                      | Quem usa                    | Onde fica                                             |
| --------------------------- | --------------------------- | ----------------------------------------------------- |
| **EVA Flow** (painel Yatta) | Dono e diretoria da Yatta   | Eva (`/dashboard`, `/produtos`, `/sistema` …)         |
| **Sistema do cliente**      | Equipe do Celomar e do Luto | GestorFlow web, um endereço por cliente, banco da Eva |
| **Serviços comuns** (motor) | As duas camadas acima       | Banco da Eva: registro, login, cobrança, mensagens    |

Regra de ouro: **um assunto, uma tabela**. Se a Eva e o GestorFlow guardam a mesma coisa, uma das
duas vira a oficial e a outra só lê.

## 3. Módulos do GestorFlow: o que vira tela ou recurso da Eva

| Parte (PR)                      | O que tem                                                                                                  | Vira na Eva                                                                                                                              |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| **Núcleo multi-tenant** (#636)  | empresas, unidades, papéis, permissões, isolamento por empresa (RLS + testes)                              | Base do schema `gestor`. No EVA Flow: lista de clientes da plataforma (Sistema EVA → GestorFlow).                                        |
| **Módulos genéricos** (#637)    | pessoas, catálogo, vendas, contratos, financeiro do cliente, cobrança, formulários, documentos, importação | Ficam no sistema do cliente. No EVA Flow: quais módulos cada cliente tem ligados (aba da instância em Clientes e instâncias).            |
| **Celomar** (#643)              | veículos, recebíveis, locação, vitrine, functions `gestor-*`, web                                          | Sistema do Celomar. No EVA Flow: Celomar como **cliente** em Clientes e instâncias.                                                      |
| **Luto / Cruzeiro Life** (#650) | plano funerário, portal da família, mensalidade, comissão dos vendedores do Luto                           | Sistema do Luto. No EVA Flow: Luto como cliente do produto **Cruzeiro Life** em Clientes e instâncias e card Cruzeiro Life no Portfólio. |
| **Registro** (#651)             | empresa do gestor ligada ao registro central da Eva                                                        | Ligar/desligar e suspender o cliente pelo EVA Flow. Suspender na Eva fecha o sistema do cliente na hora.                                 |
| **Ponte** (#652)                | mensagens do gestor e vidas da telemedicina indo para a Eva, sem HMAC                                      | O Luto manda WhatsApp e e-mail **pela fila da Eva** e ativa vida da telemedicina na MobiMedical. Tudo começa desligado por flag.         |

## 4. O que duplica algo que a Eva já tem, e qual versão fica

| Assunto                                | Na Eva                                                               | No GestorFlow                                                               | Fica                                                                                                                                                                                 |
| -------------------------------------- | -------------------------------------------------------------------- | --------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Usuários e login**                   | `auth.users`, papéis da Eva, Empresa → Usuários                      | perfis e vínculos por empresa                                               | **Login da Eva** (já é um só). O vínculo da pessoa com o Celomar ou o Luto fica no gestor, porque é a equipe do cliente. Empresa → Usuários da Eva continua só para a equipe Yatta.  |
| **Cadastro do cliente e liga/desliga** | registro central (`eva_product_tenants`, #595 no `main`; #599, #600) | `platform_tenants`, `module_entitlements`, `tenant_domains`, flags          | **Registro da Eva.** As tabelas do gestor passam a só refletir o registro (próximo passo depois do #651).                                                                            |
| **Modo suporte**                       | sessão de suporte auditada (#600)                                    | `platform_support_sessions`                                                 | **Suporte da Eva.** O gestor passa a aceitar a sessão aberta pela Eva.                                                                                                               |
| **Conta Asaas**                        | `private.eva_billing_accounts` (uma conta por CNPJ, chave no Vault)  | chave no Vault por empresa (`gestor_asaas_api_key:<org>`)                   | **Cadastro de contas da Eva.** A conta do Celomar e a do Luto viram linhas de conta de cliente; o gestor lê o nome do segredo de lá. A conta da MobiMedical nunca é usada para eles. |
| **Cobrança (webhook Asaas)**           | caixa de eventos única (`eva_event_inbox`)                           | `gestor-asaas-webhook` + inbox próprio                                      | **Por enquanto, as duas**: o webhook do gestor já separa por empresa. Depois ele passa a gravar na caixa de eventos da Eva, e a régua do cliente continua no gestor.                 |
| **CRM**                                | leads, funil, Inbox, campanhas (vendas da Yatta)                     | clientes e vendas **do cliente** (compradores do Celomar, famílias do Luto) | **Os dois, sem misturar.** O CRM da Eva vende os produtos da Yatta. O cadastro do gestor é a carteira do cliente. Não criar um terceiro.                                             |
| **Financeiro**                         | DRE, caixa e contas da Yatta (Finance V11)                           | financeiro **do cliente**                                                   | **Os dois, sem misturar.** O que a Yatta fatura do cliente aparece no BI consolidado (#638).                                                                                         |
| **Comissão**                           | comissão por produto dos vendedores da Yatta e das revendas (#635)   | comissão dos vendedores do Luto                                             | **Os dois.** Quem recebe é diferente: vendedor da Yatta (Eva) e vendedor do cliente (gestor).                                                                                        |
| **WhatsApp e e-mail**                  | fila de mensagens da Eva, Resend                                     | notificações próprias                                                       | **Envio pela Eva** (ponte #652). O gestor só monta a mensagem.                                                                                                                       |
| **Agendador**                          | `eva-queue` e jobs da Eva                                            | `gestor.scheduled_jobs`                                                     | **Os dois por enquanto**, tudo desligado. Juntar depois de a central de saúde (#602) mostrar a carga.                                                                                |
| **BI**                                 | BI consolidado por produto e cliente (#638)                          | painel do cliente                                                           | **BI da Eva** para a Yatta; o painel do gestor fica para o cliente.                                                                                                                  |

## 5. Como o EVA Flow fica para o dono

- **Nome:** "EVA Flow" no topo, na gaveta do menu, na aba do navegador e nos títulos. A palavra
  "C-Level" sai da tela; o papel aparece como **Diretoria**. Rotas, RPCs e o papel interno `c_level`
  não mudam (PR "EVA Flow: nome do portal").
- **Produtos:** Portfólio com 4 cards (MobiMedical, MobiPedidos, FreeMobi, Cruzeiro Life; #663) e
  **Clientes e instâncias** (#616), onde aparecem Celomar e Luto.
- **Sistema EVA → GestorFlow:** área nova da plataforma. Mostra os clientes que rodam no GestorFlow,
  o estado de cada um (piloto, ativo, suspenso) e as partes da plataforma. Ligar, desligar e suporte
  continuam em Clientes e instâncias.

**Cuidado com o nome:** existe um projeto Supabase de teste antigo chamado "EVA Flow"
(`roubjeptwytkdxzgvbfh`, do Super Gestor/Celomar). Ele **não** é o EVA Flow da Eva e vai ser
desativado depois da homologação no banco da Eva.

## 6. Ordem de merge

Nenhum passo abaixo aplica nada em produção. Migrations só depois da Fase 0 (#611), com backup.

1. **Menu e produtos (só tela):** #662 (menu enxuto) → #661 (sem seletor de empresa) → #626 (kit
   MobiPedidos) → #663 (um produto de cada) → #664 (código canônico, banco).
2. **Registro:** #596 → #599 → #600 → #616 (Clientes e instâncias). O #616 faz rebase sobre o #663.
3. **GestorFlow no banco:** #636 → #637 → #643 (Celomar) → #650 (Luto) → #651 (registro) → #652
   (ponte). Cada um troca a base para `main` depois que o anterior entra. Ao entrar o #651, a
   instância do Luto aponta para `CRUZEIRO_LIFE` (a parte 60 do seed de homologação, #649, já provisiona o Luto como Cruzeiro Life).
4. **EVA Flow, nome do portal:** depois do grupo 1, porque mexe nos mesmos arquivos de cabeçalho.
   Conflitos são só de texto.
5. **EVA Flow, área GestorFlow:** depois do #616 e do #651.
6. **Depois (PRs futuros):** gestor lendo o registro e o suporte da Eva; contas Asaas do gestor no
   cadastro de contas da Eva; webhook do gestor na caixa de eventos; tela de provisionar cliente
   novo pelo EVA Flow.

## 7. O que só o dono decide

1. Confirmar "Diretoria" como nome do papel na tela (no lugar de "C-Level").
2. Confirmar o lugar do GestorFlow no menu: **Sistema EVA** (proposta) ou seção própria.
3. Data para desativar o projeto de teste antigo "EVA Flow" (`roubjeptwytkdxzgvbfh`). O convite do
   dono lá vence em 25/10.
4. Tudo que o #601 já lista para produção: expor `gestor` na API, URLs de retorno, segredos
   `GESTOR_*`, chaves Asaas de cada cliente, DNS.
