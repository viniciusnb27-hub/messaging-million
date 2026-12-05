# Segurança e LGPD

[← Índice](README.md) · Anterior: [Tecnologia](tecnologia.md) · Próximo: [Glossário](glossario.md)

## 1. Papéis e o que cada um vê

Papéis da equipe na Eva (`user_roles`), por empresa:

| Papel (na tela)      | Código              | O que pode                                                                                                                                                                                              |
| -------------------- | ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Administrador        | `admin`             | Tudo da empresa, inclusive Usuários.                                                                                                                                                                    |
| Diretoria (EVA Flow) | `c_level`           | Visão geral, Financeiro, Comercial, Produtos, Empresa, Sistema EVA. O **dono do EVA Flow** (confirmado pelo servidor) é o único que abre telas "só dono" (Integrações, Orquestra) e emite PIX de venda. |
| Gestor comercial     | `sales_manager`     | Clientes, Operação, Pessoas, Academy.                                                                                                                                                                   |
| Supervisor           | `supervisor`        | Equipe, clientes, vendas, resultados do time.                                                                                                                                                           |
| Gestor de franquia   | `franchise_manager` | **Minha Unidade** (`/franquia`): leads, clientes, equipe, comissão, financeiro e BI **só da própria unidade**; só leitura do resto.                                                                     |
| Vendedor             | `seller`            | Meu Dia, Conversas, Clientes, Minhas vendas, Academy. Só vê leads da própria carteira (e os da fila da franquia dele).                                                                                  |
| Operador             | `user`              | Operação.                                                                                                                                                                                               |
| Cliente              | `client`            | Minha Saúde (legado). Clientes de verdade usam o **portal do paciente**, com login próprio (CPF + código/PIN), separado do login da equipe.                                                             |

Além do papel, cada tela e cada ação exigem uma **capacidade** (ex.: `finance.management.read`, `org.manage`) e uma **chave de recurso** da empresa (ex.: `eva.executive_bi`). Papel, capacidade e chave precisam bater; senão a tela volta para a Visão geral. Isso explica por que um dono com duas empresas pode "não ver" o BI: a empresa selecionada no navegador era outra.

Isolamento por empresa e por franquia é feito **no banco** (RLS): mesmo que uma tela erre, uma regra "trava" (`crm_tenant_isolation`) impede ver linha de outra empresa; o vendedor de fora não vê lead de franquia (teste pgTAP).

## 2. Classificação dos dados

| Classe                  | Exemplos                                                      | Onde ficam                                                              | Quem acessa                                                                                                   |
| ----------------------- | ------------------------------------------------------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| **Sensíveis (saúde)**   | agendamentos, consultas, PA, prontuário                       | LSX (prontuário) e schema `private` da Eva (estado do plano, vínculos)  | Profissionais de saúde na LSX; na Eva, só funções do servidor. Navegador nunca acessa `private`.              |
| **Pessoais de cliente** | nome, CPF, telefone, e-mail, CNPJ do responsável, dependentes | `crm_leads`, contas do paciente (`private.eva_patient_auth_*`)          | Equipe com RLS por empresa/carteira; paciente só a própria conta.                                             |
| **Financeiros**         | plano, valores, status de pagamento, cobranças                | Finance V11 (`eva_finance_*`) e Asaas                                   | Financeiro e diretoria; paciente vê só o próprio. Dados de cartão **não** ficam na Eva (vão direto ao Asaas). |
| **De acesso**           | códigos OTP, PIN, IP, navegador                               | guardados só como resumo criptográfico (hash); IP nunca em texto aberto | Só o servidor.                                                                                                |
| **Internos**            | folha/RH, comissões, chaves de API, flags                     | schema `private`                                                        | Só funções do servidor.                                                                                       |
| **Leads de prospecção** | base do Cofre                                                 | Cofre (Postgres só leitura) e `crm_leads`                               | Equipe comercial; envio só com segmento aprovado e opt-out respeitado.                                        |

## 3. Controlador, Encarregado e documentos

- **Controlador:** MOBIMEDICAL LTDA, CNPJ 67.043.320/0001-08, Rua João Stenzowski, 503, Novo Mundo, Curitiba/PR, CEP 81020-120 (confirmado pelo dono em 18/10/2026).
- **Encarregado (DPO):** Ederson Romualdo da Costa Junior. Canal: `juridico@mobimedical.com.br`.
- **Termos de Uso do portal:** versão 1, vigente desde 16/10/2026 (`/termos`).
- **Política de Privacidade do portal:** versão 2, vigente desde 17/10/2026 (`/privacidade`). Ela cita LSX, Asaas, WhatsApp e provedores de conexão, Supabase (AWS São Paulo) e Contabo (União Europeia).
- O portal **bloqueia o paciente logado até aceitar a versão atual** dos dois documentos e registra o aceite (versão, hash do texto, data, navegador, resumo do IP). Mudou uma vírgula → nova versão → nova migration e novo aceite de todo mundo.
- Base legal principal: execução de contrato, tutela da saúde (art. 11, II, "f"), prevenção à fraude e obrigação legal. Dados de saúde não são usados para publicidade e não são vendidos.

## 4. Transferência internacional

- **Banco, Auth e funções:** Supabase na AWS, região São Paulo (`sa-east-1`), Brasil.
- **Servidor do aplicativo (CRM e portal):** VPS Contabo na **União Europeia**. O app processa dados em trânsito (sessões, BFF do paciente) e não guarda banco de dados próprio; mesmo assim é transferência internacional (art. 33 da LGPD) e está declarada na Política.
- **WhatsApp/Meta e provedores de IA (OpenAI, Google, DeepSeek):** processam fora do Brasil o conteúdo das conversas de venda. A Política do portal não cobre a IA no WhatsApp (o portal não envia dados à IA); **a confirmar com o dono** se a política geral da MobiMedical cita o atendimento automatizado.
- Trazer o servidor para o Brasil (ou para a AWS São Paulo) eliminaria a transferência do app: decisão de arquitetura para o dono.

## 5. Retenção e direitos do titular

- Prontuário e registros clínicos: mínimo **20 anos** (Lei 13.787/2018), na LSX. Dados fiscais: prazos tributários. Registros de acesso e aceite: enquanto necessários para provar o cumprimento da LGPD.
- A Eva tem um fluxo de **pedidos de privacidade** (exportação e eliminação, `submit_privacy_request`) e um worker de retenção que apenas **lista candidatos** com mais de 5 anos (decisão do dono, 26/10; o descadastro nunca expira), sem apagar nada sozinho (`EVA_DATA_RETENTION_ENABLED=false` até ser homologado). Bloqueios legais (legal hold) impedem a eliminação.
- Pedido de titular (acesso, correção, eliminação, portabilidade, revogação): chega em `juridico@mobimedical.com.br`; o DPO registra, responde em até 15 dias e executa com o financeiro/TI. Dados com guarda legal (prontuário, fiscal) não são eliminados; são informados ao titular.

## 6. Consentimento para contato comercial

- Em 14/08/2026 o responsável pelo produto declarou que a base de leads do piloto tem consentimento para o contato comercial planejado.
- Isso **não dispensa** os controles técnicos: campanha aprovada, segmento, supressões, opt-out, deduplicação, janela e limite por chip. Leads novos ou importações precisam de fonte com base legal (a confirmar com o dono: legítimo interesse documentado ou consentimento).
- Toda mensagem de prospecção diz como sair ("responda SAIR"); quem sai não recebe mais.

## 7. Proteções que existem (auditoria de 16–17/10/2026)

- 100% das tabelas do schema `public` com RLS; trava adicional de isolamento por empresa nas tabelas quentes.
- Dados do paciente em schema `private`, inacessível pelo navegador; sessão de paciente não usa a API da equipe.
- Todas as funções poderosas (SECURITY DEFINER) com `search_path` fixo.
- Visitante anônimo só executa 1 função pública inofensiva.
- Login do paciente: OTP pelo WhatsApp, PIN com hash lento (bcrypt + pepper fora do banco), pausa por CPF (5 erros/15 min; 10 erros/24 h) e por rede, resposta neutra (não revela se o CPF existe), aviso no WhatsApp em login de aparelho novo e troca de PIN, bloqueio por inatividade em 15 minutos.
- Webhooks de WhatsApp com token por dispositivo (só o hash é guardado; rotação com 15 minutos de sobreposição).
- Auditoria de comandos sensíveis (`eva_commands`, ledger de eventos).

Pendências recomendadas pela auditoria (parte no PR #471, ainda não aplicado): ligar a proteção contra senhas vazadas no Supabase Auth (1 clique no painel); revogar permissões padrão de `anon` em tabelas; otimizar as 34 políticas que recalculam o usuário por linha; ligar RLS nas 81 tabelas do `private`; tornar o bucket `agent-media` privado (depende do código); índices em chaves estrangeiras quentes.

### Auditoria do banco de 23/10/2026 (migration `20261023180000`)

- **Tokens dos chips** (`public.devices`): o navegador (equipe e paciente) não lê nem grava `api_url`, `api_token`, `admin_token`, `instance_token`, `evolution_api_url` e `evolution_api_key`. As credenciais ficam em `private.device_credentials` e só as Edge Functions (service_role) as leem, por `get_device_credentials_for_service`. As telas de chips leem só id, nome, número, status e saúde. pgTAP `eva_auditoria_banco_hardening`.
- **`agent-media` continua público** de propósito: a mídia do agente vai ao WhatsApp por URL pública (`WizardStep4`).
- **Papel `academy_app`** (login do app Next.js do Academy, fora do repositório): vale até **22/11/2026**. As policies `academy_app_*` com `USING (true)` valem só para esse papel e ficam até a integração do Academy na EVA.

**Rotação do `academy_app`** (dono ou TI, a cada 30 dias, antes de vencer; a senha nunca vai para o repositório nem para migration):

1. Gerar uma senha nova forte (32+ caracteres) no gerenciador de senhas.
2. No SQL Editor do Supabase de produção: `alter role academy_app with password '<nova>' valid until '<hoje + 30 dias>';`
3. Atualizar a conexão do Academy no Easypanel (variável com a URL do banco) e reiniciar o serviço.
4. Conferir o login em `academy.yattatecnologia.com` e, no banco, `select rolvaliduntil from pg_roles where rolname = 'academy_app';`.
5. Se o papel vencer sem rotação, o Academy para de entrar no banco; os passos 2 e 3 resolvem.

## 8. Regras para quem mexe no sistema

1. Nunca copie dados de produção para a máquina local; use agregados ou dados de teste.
2. Nunca leia o cofre (Vault), senhas ou tabelas de usuários "só para ver".
3. Nunca envie mensagem real, PIX real ou e-mail real para testar sem pedido do dono; use os caminhos de teste (`asaas-nominal-pix` de R$ 5, número interno).
4. Toda mudança em login, portal do paciente, financeiro/Asaas, isolamento por empresa e deploy passa por **revisão humana**.
5. Credencial que vazou: **remover, rotacionar e registrar** o incidente.
6. Acesso de terceiros (consultor, agência): usuário próprio, papel mínimo, desativar ao fim.

## 9. Incidente de segurança ou de dados: o que fazer

1. **Conter**: desligar o que vaza (pausar campanhas, desativar usuário, revogar chave, rotacionar segredo). Para vazamento de chave de fornecedor: rotacionar no painel do fornecedor e atualizar o segredo no Supabase/VPS.
2. **Registrar**: data/hora, o que aconteceu, dados envolvidos (quais classes, quantas pessoas), quem descobriu, o que foi feito. Guardar em lugar fora da Eva (a confirmar com o dono onde).
3. **Avaliar o risco** com o DPO: pode causar dano relevante aos titulares? (dados de saúde = sim, por padrão).
4. **Comunicar**: se houver risco relevante, comunicar a **ANPD** e os **titulares** em prazo razoável (a ANPD orienta 3 dias úteis a partir do conhecimento). Texto e envio: DPO.
5. **Fornecedores**: avisar LSX/Asaas/Supabase quando o incidente os envolver.
6. **Corrigir e aprender**: PR com a correção (forward-fix), rodar os advisors do Supabase, atualizar este documento.

Contatos: DPO `juridico@mobimedical.com.br`; suporte Supabase pelo painel; ANPD pelo site `gov.br/anpd`.

## Apêndice técnico

- Políticas e versões: `src/lib/patient-terms-of-use*.ts`, `src/lib/patient-privacy-policy*.ts`; registro no banco em `private.eva_patient_terms_versions` / `eva_patient_privacy_policy_versions` (append-only).
- Pedidos de privacidade: `docs/privacy-retention.md`; funções `submit_privacy_request`, `*_for_service`.
- Auditoria completa do Supabase: relatório de 16–17/10/2026 (fora do repositório; resumo acima). Hardening proposto: PR #471 (`eva_hardening_supabase_20261020`).
- Login do paciente: `docs/releases/portal-paciente-pin-conta-20261018.md`; `src/lib/patient-pin-policy.ts`.
- Isolamento de franquia: política `crm_franchise_lead_read_scope` (teste pgTAP no release `eva_franquia_vendas_20261018`).
