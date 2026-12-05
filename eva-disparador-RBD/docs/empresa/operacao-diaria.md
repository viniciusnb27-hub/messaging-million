# Operação diária (runbooks)

[← Índice](README.md) · Anterior: [Fluxos](fluxos.md) · Próximo: [Financeiro](financeiro.md)

Quem opera: a pessoa de TI/operação do dia. Tudo aqui é feito **pela tela do CRM** ou por painéis de fornecedores. Nada aqui exige mexer no banco ou no servidor; quando exigir, o passo manda chamar quem tem acesso técnico ([Tecnologia](tecnologia.md)).

## 1. O que conferir todo dia (10 minutos)

| #   | Onde                                                               | O que olhar                                                                           | Se estiver errado                                    |
| --- | ------------------------------------------------------------------ | ------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| 1   | `crm.yattatecnologia.com/readyz`                                   | Responde `ok` e mostra o cabeçalho `X-EVA-Release` com a versão publicada.            | Site fora: ver "Sistema fora do ar" abaixo.          |
| 2   | **Sistema EVA → Visão do sistema** (`/sistema`)                    | Agentes ativos > 0, chips bloqueados = 0, dispositivos com falha = 0.                 | Chip caído: runbook 7.                               |
| 3   | **Sistema EVA → Dispositivos** (`/devices`)                        | Cada chip em uso aparece **connected**.                                               | Runbook 7.                                           |
| 4   | **Comercial → Inbox** (`/inbox`)                                   | Conversas transferidas pela IA têm resposta do vendedor no mesmo dia.                 | Falar com a franqueada.                              |
| 5   | **Comercial → Leads e pipeline** (`/crm`)                          | Leads novos de ontem estão atribuídos; nenhum lead de teste (DEMO, "Teste") no funil. | Limpar leads de teste só com SQL revisado pelo dono. |
| 6   | **Financeiro → Contas a receber** (`/financeiro/operacao/receber`) | Pagamentos de ontem conciliados; nada "vencido" sem explicação.                       | Runbook 10.                                          |
| 7   | **Sistema EVA → Logs** (`/logs`)                                   | Sem erro repetido nas últimas 24 h (503 isolado de boot é normal).                    | Anotar e abrir chamado técnico.                      |
| 8   | Painel do **Asaas**                                                | Saldo e cobranças de ontem batem com o CRM.                                           | Runbook 10.                                          |
| 9   | Painel do **Supabase** → projeto `cuzhggjtfamlhdvbzafj`            | Sem alerta de uso (banco, Auth, Edge Functions).                                      | Abrir chamado técnico.                               |

Toda semana, além disso: **Gestão → Revendas** (vendedores ativos, revenda liberada), **Gestão → BI executivo**, e a lista de pendências de conciliação (`eva_data_quality_issues`, visível para a diretoria na área financeira do EVA Flow).

## 2. Criar um usuário (vendedor, gestor, franqueada)

Área sensível (login): só o dono ou um admin cria.

1. **Empresa → Usuários** (`/admin/users`) → novo usuário: nome, e-mail, **papel** (Vendedor, Supervisor, Gestor comercial, Gestor de franquia, Diretoria (EVA Flow)), **empresa MobiMedical**.
2. O convite chega por e-mail (Supabase Auth). A pessoa define a senha. Recomendação: ligar no Supabase a proteção contra senhas vazadas (Authentication → Password security).
3. Vendedor: depois do usuário, incluir na equipe (runbook 3). Franqueada: criar a revenda (runbook 4).
4. Saída de alguém: **desativar** o usuário (não apagar) e desativar na equipe da revenda. Isso tira a pessoa do rodízio e corta o acesso.

## 3. Incluir um vendedor na franquia

1. O vendedor já precisa ter conta com papel **Vendedor** na MobiMedical (runbook 2).
2. **Gestão → Revendas** → abrir a revenda → **Adicionar vendedor**: escolher a pessoa e o tipo **CLT** ou **MEI**. Alternativa: a franqueada faz o mesmo em **/franquia → Equipe**.
3. Se for CLT: a franqueada define a **meta do mês** em /franquia → Equipe. Sem meta, a comissão do CLT fica zerada (com aviso).
4. O vendedor entra no rodízio quando estiver **ativo** e, de preferência, marcado como **disponível** em Meu Dia.
5. Treinamento: Academy (`/academy`) e os guias do piloto (Guia do Vendedor, Roteiro de Conversa, Regras de Comissão). Os três pontos que não podem faltar: mandar só a cobrança padrão, nunca link ou PIX montado à mão; contar fidelidade e 7 dias em toda venda; ler a conversa da Eva antes de escrever.

## 4. Criar e liberar uma franquia (revenda)

1. Criar o usuário da franqueada com papel **Gestor de franquia** (runbook 2).
2. **Gestão → Revendas → Nova revenda**: nome, dona (a franqueada), modelo comercial (hoje `mobimedical_revenda_20261004`, 30%). A tela cria a unidade, o time comercial e a **fila de entrada** da franquia juntos.
3. Adicionar os vendedores (runbook 3).
4. Conferir em Gestão → Revendas os dois cartões de referência: **Imposto de referência** (15,5%) e **Referência LSX por vida** (R$ 6,90). Sem eles, a participação fica bloqueada.
5. **Liberar para vender** (botão na revenda). A partir daí, toda transferência da IA vai para a equipe dela em rodízio. Para parar: **Suspender vendas** (o lead da fila dela passa a ser recusado na venda).
6. Contrato de franquia assinado fica fora do sistema (a confirmar com o dono onde).

## 5. Conceder ou revogar a cortesia da equipe

1. Entrar no **EVA Flow com a empresa MobiMedical selecionada**. (Atenção: se o dono tiver mais de uma empresa, o CRM pode abrir na primeira em ordem alfabética, "Freemobi"; o cartão de cortesia só funciona na MobiMedical.)
2. Abrir o cartão **"Cortesia — equipe interna"** (área de gestão da empresa).
3. **Conceder a todos que estiverem prontos**, ou conceder/revogar pessoa a pessoa. A tela diz o que falta para quem não estiver pronto (por exemplo, sem CPF ou sem conta no portal).
4. A pessoa entra no portal do paciente com o próprio CPF e tem o plano sem cobrança. Vale para colaboradores e vendedores da Eva e das franquias (CLT ou MEI), só para o titular, sem dependentes. Não gera receita, comissão nem participação.

## 6. Pausar e retomar campanhas de WhatsApp

- **Pausar uma campanha**: **Comercial → Campanhas** (`/campaigns`) → campanha → Pausar. Mensagens já na fila param de sair.
- **Pausar tudo, agora**: pedir a quem tem acesso técnico para desligar `WHATSAPP_CAMPAIGNS_ENABLED` e `OUTBOUND_MESSAGES_ENABLED` no `scheduler.env` da VPS e recriar o agendador (ou usar o workflow `set-reactive-whatsapp-scheduler.yml`). Respostas da IA continuam se `AGENT_REPLIES_ENABLED` ficar ligado.
- **Retomar**: campanhas só saem com segmento aprovado, chip conectado abaixo do limite diário e o efeito externo `whatsapp` liberado para a MobiMedical. Confira também se o agente da campanha tem **escopo de resposta** vigente (sem ele, a IA não responde às respostas da campanha; renovar por dia).
- Nunca ligue campanha num chip em maturação (dias 1 a 3) ou acima do limite da rampa (runbook 8).

## 7. Chip de WhatsApp desconectado

Sintomas: no `/devices` o chip aparece **disconnected**, a IA não responde, "Chips bloqueados" > 0 no Sistema EVA.

1. Confirme no `/devices` (com a operação MobiMedical selecionada) o estado do chip e a hora do último webhook.
2. Causas comuns: celular desligado ou sem internet por dias (o WhatsApp derruba "aparelhos conectados" depois de ~14 dias offline), WhatsApp reinstalado, número banido pela Meta, instância UAZAPI reiniciada.
3. Abra o chip → **Conectar** → **QR Code**: leia com o WhatsApp do celular em _Aparelhos conectados_. Ou **Código de pareamento**: digite o número na Eva e o código de 8 caracteres no celular.
4. Quando voltar a **connected**, a Eva grava o telefone e configura o webhook de novo. Conversas que chegaram enquanto estava fora **não são recuperadas**.
5. Se o número foi **banido**: tire o chip do rodízio dos agentes (Agente → Dispositivos), marque como bloqueado e comece outro número (runbook 8). Não insista em reconectar número banido.
6. Mantenha o celular do chip **ligado, carregando e com o WhatsApp aberto de vez em quando**.

## 8. Número novo (Salvy ou físico) e rampa de aquecimento

Resumo do runbook Salvy/UAZAPI de 16/10/2026:

1. **Comprar** o número no painel da Salvy (DDD 41 para Curitiba). Compre **1** primeiro e observe 7 dias antes de comprar vários. A Salvy desaconselha número virtual no WhatsApp de celular (a Meta pode bloquear, sobretudo no Android); prefira iPhone.
2. **Registrar**: instalar o WhatsApp Business no celular, informar o número, pedir verificação por SMS. O código chega no **painel da Salvy** (a Eva só registra "chegou um código", nunca guarda o código). Digitar no app. Preencher nome comercial e foto.
3. **Criar a instância** em `/devices` → **Criar nova** (com a operação MobiMedical selecionada) e **conectar** por QR ou pareamento.
4. **Rodízio**: no Agente → Dispositivos, incluir o chip com **peso 1** e **limite diário baixo**. Nunca deixe o padrão de 200.
5. **Rampa** (manual, no limite diário do agente):

| Fase          | Dias desde a conexão | Limite diário | Observação                                    |
| ------------- | -------------------- | ------------- | --------------------------------------------- |
| 0 — maturação | 1 a 3                | 0 em campanha | só conversa manual com contatos conhecidos    |
| 1             | 4 a 7                | 20            | só leads quentes; olhar bloqueios e denúncias |
| 2             | 8 a 14               | 50            |                                               |
| 3             | 15 a 21              | 80            | só se a fase 2 não teve queda                 |
| 4             | 22+                  | 120 (teto)    |                                               |

6. Aquecimento: use o **Automind** pelo painel `/warmup` (abaixo). Enquanto o chip aquece ele fica fora do rodízio de venda; a rampa do limite diário da tabela acima vale depois que ele entra no rodízio.

### Aquecer um chip pelo Automind (Yatta Aquecimento)

Desde 19/10/2026 o aquecimento é feito pelo **Automind** (o maturador do Raul): ele conversa pelo chip durante alguns dias, a Eva conta os dias e só depois o chip entra no rodízio de venda. O motor interno "chips conversando entre si" (PR #532) foi **desligado**.

**O que precisa estar ligado (uma vez):**

1. Orçamento ligado em **Plano de chips** (`/devices/plano`). Ele é o botão de desligar: desligado, nenhum chip entra no Automind e os que estão lá são tirados na próxima rodada.
2. Duas variáveis nas Edge Functions (Supabase → Edge Functions → Secrets), só depois das 2 confirmações com o Raul abaixo:
   - `AUTOMIND_WARMUP_ENABLED=true`
   - `AUTOMIND_WARMUP_EMPRESA_ID=<id da operação MobiMedical>` (só essa empresa pode usar o Automind).
3. No agendador da VPS (`scheduler.env`): `AUTOMIND_WARMUP_ENABLED=true`. Isso liga só a **rodada de saída** (tira do Automind quem cumpriu os dias, foi aposentado ou teve o orçamento desligado). Entrar no Automind é sempre um clique seu.

As credenciais `AUTOMIND_*` (endereço e senha do Automind) já estão nas secrets desde 17/07; não mexa nelas.

**Passo a passo por chip:**

1. Conecte o chip em `/devices` (UAZAPI) e **não** coloque no rodízio do Agente. Um chip que já está no rodízio de venda é recusado.
2. Abra **Aquecimento** (`/warmup`), escolha o chip em "Adicionar ao pool", dê um apelido e um motivo.
3. Clique em **Aquecer com Automind** e confirme. Clicar duas vezes não manda de novo.
4. Acompanhe no painel: "X de 7 dia(s) no Automind" e a nota de 0 a 100 (dias no Automind + saúde do chip na UAZAPI).
5. Depois de **7 dias** (padrão; mude em "Dias no Automind antes de vender"), a Eva tira o chip do Automind e o Plano de chips coloca no rodízio do agente. Para liberar antes, use **Liberar para venda**.

**Para tirar:** **Tirar do aquecimento** (só tira do Automind) ou **Aposentar** (sai do pool e do Automind). Desligar o orçamento tira todos na próxima rodada.

**Se aparecer "Resultado desconhecido":** o Automind não respondeu a tempo. A Eva **não tenta de novo sozinha**. Pergunte ao Raul se o chip está lá e registre em **Confirmar com o Raul**.

**Duas confirmações pendentes com o Raul antes de ligar:**

1. Que a credencial `AUTOMIND_BASIC_AUTH` que está no cofre é **válida** e autorizada (não passe a senha por chat).
2. Que o Automind **só conversa com chips de teste/maturação dele**, nunca com pessoas de verdade (clientes ou contatos).

### Aquecimento observado: separar o robô do cliente (desde 09/11/2026)

**Atenção:** sem a flag ligada, a regra antiga continua valendo, e ela descarta **toda** mensagem recebida num chip inscrito no Automind, inclusive a de cliente. Antes de disparar por um chip inscrito, tire o chip do Automind ou ligue o aquecimento observado.

Com o aquecimento observado ligado, a mensagem num chip em aquecimento segue uma de três regras:

- **Aquecimento:** número da lista de parceiros (marcado por você, lista do Automind ou "é aquecimento" na revisão) ou outro chip da mesma empresa. Fica fora do funil, sem lead, conversa ou IA, e aparece em **Integrações → Automind → Aquecimento por chip**, guardado por 15 dias.
- **Cliente:** quem já tem conversa, lead ou é destinatário de campanha, ou foi marcado como cliente por você. Segue o funil normal.
- **Revisar:** qualquer outro número. A conversa e o lead entram no funil, mas a IA espera você decidir em **Para revisar**: "É cliente" ou "É aquecimento". Se ninguém decidir em **2 horas**, a IA responde como cliente.

**Ligar, sempre junto (os dois na mesma hora):**

1. Flag `eva.aquecimento_observado` ligada para a empresa MobiMedical.
2. No agendador da VPS (`scheduler.env`): `AUTOMIND_WARMUP_OBSERVED_SWEEP_ENABLED=true`. Sem ela, o prazo de 2 h só vence quando chega outra mensagem, e um cliente pode ficar esperando.

Opcionais, depois:

- `eva.aquecimento_revisar_llm` mostra na revisão uma sugestão de uma IA curta. A sugestão não decide nada.
- **Ciclo automático:** `eva.aquecimento_ciclo` mais `AUTOMIND_WARMUP_ENABLED=true` e `AUTOMIND_WARMUP_CYCLE_ENABLED=true` nas Edge Functions. Com eles, o chip sai do Automind ao entrar em disparo e volta depois de `AUTOMIND_WARMUP_IDLE_HOURS` horas (padrão 6) sem envio. Ele nunca volta enquanto estiver no rodízio de venda, com campanha agendada ou com conversa ao vivo.

**Desligar:** desligue a flag `eva.aquecimento_observado` e volta a valer a regra antiga. A variável do agendador pode ficar ligada.

## 9. Cliente que não consegue entrar no portal

O portal tem dois caminhos: **CPF + PIN** (4 números, vale em qualquer aparelho) e **CPF + código pelo WhatsApp**. Primeiro acesso: CPF → código no WhatsApp → cria o PIN.

| Sintoma                                              | Causa provável                                                                                                                          | O que fazer                                                                                                                                                                                                                                      |
| ---------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| "Não recebo o código no WhatsApp"                    | O CPF não é de um paciente elegível (a tela responde neutra de propósito, sem dizer se o CPF existe). Ou o telefone cadastrado é outro. | Conferir no CRM (Clientes → ficha) o CPF e o telefone do lead/cliente. Corrigir o telefone no lead. Se o CPF é de um **usuário da equipe** (gestor, vendedor), ele precisa da auto-vinculação: Clínica → "Revisar minha identidade de paciente". |
| "CPF já está em uso" no cadastro                     | O CPF já existe em outra conta da Eva (cliente antigo, teste, dependente).                                                              | Localizar a conta no CRM; se for teste, limpar com SQL revisado pelo dono; se for real, o cliente deve **entrar**, não se cadastrar.                                                                                                             |
| "PIN incorreto" várias vezes                         | 5 erros em 15 minutos pausam o PIN por ~15 minutos; 10 erros em 24 h travam até confirmar um código no WhatsApp.                        | Orientar "Entrar com código do WhatsApp" ou "Esqueci meu PIN" (cria PIN novo; os outros aparelhos são desconectados).                                                                                                                            |
| "PIN muito fácil" ao criar                           | PIN repetido, sequência, par, ano (1950 a 2039) ou padrão de teclado é recusado.                                                        | Escolher outro PIN.                                                                                                                                                                                                                              |
| Entrou mas não vê a proposta                         | Proposta vencida (7 dias) ou CPF da proposta diferente do CPF do login.                                                                 | Vendedor confere o CPF mascarado na proposta e envia de novo.                                                                                                                                                                                    |
| Entrou mas não consegue contratar                    | Não aceitou os Termos/Política atuais, ou o plano não está ativo e vinculado no catálogo.                                               | Pedir para aceitar; conferir Produtos → Planos.                                                                                                                                                                                                  |
| Tela trava em "Não foi possível conferir seu acesso" | Cookie de confiança antigo.                                                                                                             | Sair, limpar os dados do site no navegador, entrar de novo.                                                                                                                                                                                      |
| Pagou e não ativou                                   | PIX ainda não confirmado pelo Asaas, ou conciliação pendente.                                                                           | Esperar a confirmação; passou de algumas horas, runbook 10.                                                                                                                                                                                      |

Nunca peça o PIN do cliente, nunca crie PIN por ele.

## 10. Pagamento que não concilia

1. No **Asaas**, localizar a cobrança (CPF/CNPJ) e confirmar o status (recebido, pendente, estornado).
2. No CRM, **Financeiro → Contas a receber**: a parcela deve estar "paga" com a data do Asaas. Se o Asaas mostra pago e a Eva não, o webhook não chegou ou o worker não rodou: ver no Supabase os logs de `asaas-webhook` e `asaas-payment-inbox-worker`; conferir no painel do Asaas se o webhook está configurado (URL `…/functions/v1/asaas-webhook`, 4 eventos) e ativo.
3. Pendências de LSX (não conseguiu suspender/ativar) aparecem em `eva_data_quality_issues` com estado OPEN: alguém com acesso à LSX resolve lá e a próxima conciliação fecha a pendência.
4. **Estorno** (arrependimento em 7 dias): a desistência feita no portal abre a pendência `withdrawal_refund_required` com os pagamentos a devolver. Fazer o estorno no Asaas; a Eva recebe o evento e trata como suspensão/cancelamento. Comissão de venda estornada é cancelada.

## 11. Cancelar um contrato pela equipe

O normal é o próprio paciente cancelar no portal (aba Financeiro): a Eva calcula a multa, cria a cobrança PIX dela e apaga a assinatura no Asaas pelo worker. Pendências que precisam de gente: `asaas_subscription_cancel_review` (o Asaas não apagou a assinatura após 10 tentativas) e `payment_after_cancellation_refund_required` (pagamento chegou depois do cancelamento: devolver).

Quando o portal não puder ser usado (botão escondido com `VITE_PATIENT_PLAN_CANCEL_ENABLED=false`, ou o cliente pediu à equipe):

1. Conferir no CRM (Financeiro → Contratos) a data de ativação, o fim da fidelidade e o ciclo pago.
2. Calcular a multa pela regra ([Regras comerciais](regras-comerciais.md)) ou pedir ao cliente que veja a cotação no portal, se disponível.
3. Cancelar a **assinatura no Asaas** (para não cobrar o mês seguinte) e, se houver multa, criar a cobrança PIX da multa no Asaas com 5 dias úteis.
4. Registrar o cancelamento na Eva (Contratos). Cancelado pelo portal, o acesso **segue até o fim do ciclo pago**; cancelado pela Diretoria com corte imediato (decisão do dono, 26/10), o acesso termina na hora e a LSX inativa o paciente e os dependentes. No pós-pago de empresa, as vidas seguem até o fim do mês faturado.
5. Avisar a franquia, se a venda for dela: as parcelas futuras da comissão são canceladas quando o cancelamento está dentro de 3 meses.

## 12. Sistema fora do ar

1. `crm.yattatecnologia.com/readyz` não responde ou dá erro → o problema é na VPS (Contabo) ou no Traefik/Caddy. `status.supabase.com` e o painel do Supabase dizem se o banco está de pé.
2. Quem tem acesso SSH à VPS segue [Tecnologia](tecnologia.md): ver os containers (`docker ps`), os logs do web e do scheduler, e o Caddy.
3. **Nunca** faça rollback para versão antiga: produção é só _forward-fix_ (corrige com commit novo e publica um SHA novo).
4. Se o Supabase estiver fora: não há nada a fazer além de acompanhar o status e avisar a equipe; o portal e o CRM voltam sozinhos.
5. Registre o incidente ([Segurança e LGPD](seguranca-e-lgpd.md), seção de incidentes) com horário de início e fim.

## 13. Publicar uma versão nova

Resumo (detalhes em [Tecnologia](tecnologia.md)): PR aprovado e CI verde → merge em `main` → workflow **Deploy EVA production release** com o SHA completo e **só os escopos do release** (preview de migrations antes de aplicar) → conferir `/readyz` com o SHA novo → teste de fumaça (login de vendedor, funil, mensagem, portal do paciente). Deploy só com pedido do dono.

## 14. Ligar o atendimento e as vendas pelo WhatsApp (chip01)

Tela: **Sistema EVA → Integrações** (`/integracoes`), quadro **Atendimento pelo WhatsApp** (só o dono do EVA Flow vê). O quadro mostra, por chip, quem atende, até quando a IA pode responder, e os alertas em vermelho ("Parado") ou amarelo ("Atenção"). Cada clique fica registrado (`eva_commands` + `eva_event_ledger`). Nada no quadro liga o envio de campanha nem mexe na VPS.

Decisões do dono (22/10/2026): o receptivo do chip01 é o **SPIN** (Agente IA 2 - Vendas SPIN), reativado com prompt novo; a campanha do **Agente 4** também liga na **segunda 26/10**, no chip01.

**A. SPIN responde quem chama espontaneamente (ordem exata)**

1. **Prompt novo e SPIN ativo**: rode `scripts/eden-v2/sql/20261022-spin-receptivo-chip01.sql` no SQL Editor de produção, um bloco por vez (0: conferir; A: prompt novo, com o antigo guardado para desfazer; B: status ativo). O bloco 0 precisa mostrar funil **MobiMedical**, CRM ligado e clínica ligada (link assinado do portal). Teste no **Simulador** do agente (`/agents` → SPIN → Simulador): preço do Familiar, consulta grátis, pedido de falar com alguém.
2. **Produto do chip**: em **Chips** (`/devices`), o chip01 precisa estar **conectado** e com produto **MOBIMEDICAL**. Se o quadro mostrar "o funil do agente não é do produto do chip", corrija aqui.
3. **Vendedores do funil** (para a transferência): o funil MobiMedical precisa de vendedores no rodízio (ou uma revenda pronta). Sem vendedor, a IA **não** transfere e continua a conversa.
4. **Tirar o SPIN de "draining" e criar o escopo de resposta**: no quadro, no chip01, escolha **SPIN**, prazo **90 dias** e clique **Ativar atendimento**. Esse clique põe o vínculo SPIN↔chip01 como **ativo** (sai de `draining`) e cria o escopo de resposta contínuo. Não use SQL para isso. Se aparecer "Outro agente receptivo já atende este chip", o Agente 3 ainda está ativo no chip01: tire-o do chip01 em **Agentes** → Agente 3 → Editar (chips do agente) e repita. Se aparecer "A resposta da IA no WhatsApp está desligada para esta empresa", o controle `whatsapp_agent_reply` está fechado: peça a quem tem acesso técnico para liberá-lo para a MobiMedical.
5. **Respostas no agendador**: `AGENT_REPLIES_ENABLED=true` (já está).
6. **Testar com um número**: de um celular seu que nunca recebeu campanha, mande "Oi, quero saber da telemedicina" para o chip01. Em até 1 minuto: a conversa aparece no **Inbox**, o SPIN responde e o lead aparece no CRM. Peça "quero falar com uma pessoa": a IA se despede, a conversa fica **transferida** e o lead ganha vendedor.
7. **Renovar**: o quadro avisa 7 dias antes de vencer; clique **Renovar**.

**B. Campanha do Agente 4 na segunda 26/10 (ordem exata)**

O prompt do Agente 4 (fidelidade 12 meses, multa de 30%, desistência em 7 dias sem multa só se perguntarem, link assinado do portal) é corrigido pelo script `scripts/eden-v2/sql/20261022-agente4-fidelidade-link.sql` (PR #622). Antes do passo 1, rode o **bloco A** (prompt), que funciona sozinho. O **bloco B** (link assinado) só depois que o escopo `eva_venda_mobimedical_20261022` estiver publicado (migration `20261023110100` + `process-message`); até lá, o Agente 4 escreve o endereço do portal no texto.

1. **Criar a campanha** logado no EVA Flow em **Comercial → Campanhas** (`/campaigns`): agente **Agente 4**, chip **chip01**, lista pequena do primeiro dia. Não inicie ainda.
2. **Teto diário do chip**: em **Agentes** (`/agents`) → Agente 4 → Editar, nos chips do agente, limite diário do chip01 em **30 nos 3 primeiros dias**; se nenhum critério de pausa (abaixo) aparecer, suba para **50**. Não passe de 50 no chip01: ele também faz o atendimento e manda o código de acesso do portal.
3. **Autorizar os números**: no quadro, na campanha, prazo e **Autorizar números**. Números inválidos ficam de fora (o aviso diz quantos). O efeito externo `whatsapp` precisa estar liberado para a MobiMedical (controle do dono, fora da tela).
4. **Autorizar as respostas da IA** (escopo `campaign_reply`, sem SQL): na mesma campanha, **Autorizar respostas** (até 7 dias). Pode ser antes de iniciar: vale para todos os contatos da campanha, e a IA só responde quem de fato recebeu a mensagem pelo chip01. Se acrescentar contatos depois, clique de novo.
5. **Ligar o envio no agendador**: workflow `set-reactive-whatsapp-scheduler.yml` com `agent_replies_enabled=true` e `whatsapp_campaigns_enabled=true`. Ele grava o `scheduler.env` e **recria só o agendador**. `OUTBOUND_MESSAGES_ENABLED` **fica `false`**: a campanha não precisa dele (o agendador libera só o `blast-processor` com `WHATSAPP_CAMPAIGNS_ENABLED`), e ligá-lo religa follow-ups e lembretes automáticos para toda a base. O workflow recusa rodar se ele estiver `true`.
6. **Iniciar a campanha** na tela de Campanhas e acompanhar a primeira hora no Inbox.

**Critérios para pausar na hora** (pausar a campanha na tela; se for grave, workflow com `whatsapp_campaigns_enabled=false`):

- O chip01 caiu (**disconnected**) ou o WhatsApp avisou restrição/bloqueio da conta.
- Mais de **10%** dos envios do dia com falha de entrega.
- Mais de **3%** de pedidos de saída ("parar", "sair", "não quero") ou xingamentos no dia: sinal de denúncia.
- Qualquer pessoa dizendo que vai denunciar, ou reclamação de "não autorizei contato".
- Menos de 2% de respostas depois de 100 envios: lista ou mensagem ruim; revise antes de seguir.

**Risco registrado — bloqueio do número**: disparo em chip pouco aquecido é a principal causa de banimento pela Meta. O chip01 também atende os clientes e manda o código de acesso do portal: se for bloqueado, **param o atendimento e o cadastro do portal**. Por isso o teto começa baixo, a lista deve ser de quem tem relação com a MobiMedical, e qualquer critério acima pausa tudo. Chips Salvy: comprar **1 chip de teste** e aquecer por **7 dias** (runbook 8); depois **3 a 5** chips, para tirar o disparo do chip01.
