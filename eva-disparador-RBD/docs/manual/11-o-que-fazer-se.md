---
titulo: O que fazer se…
resumo: Passo a passo para os problemas mais comuns, do site fora do ar ao cliente que não entra.
icone: alert
tipo: perguntas
---

# O que fazer se…

Cada item abaixo é um roteiro curto. Clique para abrir. Quando um passo exige mexer no banco ou no servidor, ele manda chamar quem tem acesso técnico: **ninguém precisa digitar SQL na produção** para seguir este capítulo.

## Sistema e site

### …o site estiver fora do ar

1. Abra `crm.yattatecnologia.com/readyz`. Se não responder, o problema é na VPS ou na rede.
2. Abra o painel do **Supabase** e veja se há aviso de incidente ou de uso.
3. Chame quem tem a chave SSH da VPS para rodar `docker ps` e ver os logs do `eva-web`.
4. **Não volte para uma versão antiga.** Se uma versão nova quebrou, a correção é um commit novo e um deploy novo (forward-fix).
5. Avise a equipe e as franquias pelo grupo, com previsão.

### …uma versão nova quebrou alguma tela

1. Anote a tela, o horário e o que aparece.
2. Confira em `/readyz` qual SHA está no ar (`X-EVA-Release`).
3. Abra um chamado técnico com isso. A correção vem num PR novo, com CI verde, e um deploy novo do SHA corrigido.

### …alguém pedir uma senha, chave ou token por mensagem

**Não envie.** Segredos nunca saem do lugar onde moram (veja [Operação e tecnologia](operacao-e-tecnologia.md#onde-ficam-os-segredos-so-os-nomes)). Se uma chave vazou, ela precisa ser **removida e trocada (rotacionada)** no painel do fornecedor, não escondida.

## Clientes e portal

### …um cliente não conseguir entrar no portal

1. Confirme que ele está usando **o mesmo CPF** do cadastro.
2. Veja se o CPF já foi usado em **outra conta** da EVA (é a causa mais comum).
3. O código de acesso chega pelo **WhatsApp do chip01**: se o chip estiver desconectado, o código não chega (veja "um chip cair" abaixo).
4. Roteiro completo: [Operação diária, item 9](../empresa/operacao-diaria.md).

### …um cliente pagar e o plano não ativar

1. Confira no painel do **Asaas** se o pagamento está confirmado.
2. Em **Financeiro → Contas**, veja se o pagamento aparece conciliado.
3. Se não aparece, procure a pendência de conciliação (`eva_data_quality_issues`) na área financeira do EVA Flow.
4. Se a LSX recusou a ativação, a conciliação fica **UNKNOWN**: uma pessoa precisa revisar. Roteiro: [Operação diária, item 10](../empresa/operacao-diaria.md).

### …um cliente quiser cancelar

1. Oriente o cliente a cancelar **sozinho no portal**, aba Financeiro: ele vê a multa exata antes de confirmar.
2. Pessoa física em até 7 dias da ativação: desistência **sem multa**; o financeiro devolve o pagamento à mão no Asaas.
3. Se o cliente não consegue pelo portal, o financeiro cancela pela equipe ([Operação diária, item 11](../empresa/operacao-diaria.md)).

### …um cliente pagar depois de cancelar

O pagamento **não libera acesso** e vira uma pendência de reembolso para a diretoria. Devolva pelo Asaas.

### …um cliente perguntar por exame, receita ou especialidade

A telemedicina da MobiMedical é pronto atendimento por vídeo. **Não prometa** exame, receita, atestado ou especialidade. Urgência e emergência: SAMU 192.

## WhatsApp

### …um chip cair (desconectado)

1. Veja em **Sistema EVA → Chips** qual chip está **disconnected**.
2. Reconecte pelo **QR Code** com o celular do chip.
3. Se o WhatsApp avisou **restrição ou bloqueio**, **pause as campanhas** na hora (tela de Campanhas) e não reconecte para disparar.
4. Lembre: se o chip01 cair, param o atendimento **e** o código de acesso do portal.

### …a IA não responder no WhatsApp

1. Confira se o chip tem um **agente receptivo ativo** (sem ele, a mensagem é descartada).
2. Veja se o **escopo de resposta** não venceu: o quadro **Atendimento pelo WhatsApp** (`/integracoes`) avisa 7 dias antes; clique **Renovar**.
3. Confira se `AGENT_REPLIES_ENABLED` está ligada no agendador.

### …a IA falar um preço errado

1. O preço deve vir do **catálogo aprovado**, não do texto do agente.
2. Procure valor escrito à mão no prompt do agente (`/agents`) e remova.
3. Confira o plano em **Produtos → MobiMedical (planos)** (ativo e vinculado ao portal).

### …alguém reclamar que não autorizou contato ou ameaçar denunciar

1. **Pause a campanha** na hora.
2. Marque o contato como opt-out (ele não recebe mais nada).
3. Registre a fonte do lead e avise o dono (DPO).

## Dinheiro

### …uma franquia perguntar quanto vai receber

1. Ela vê o extrato em **/franquia → Financeiro**; a diretoria vê em **Empresa → Revendas**.
2. Lembre que o **repasse está pausado** na EVA: o pagamento é feito fora do sistema, com base nas telas.
3. Contas e exemplos: [Dinheiro e comissões](dinheiro-e-comissoes.md).

### …um vendedor disser que a comissão veio zerada

1. Vendedor **CLT sem meta** no mês recebe zero (aviso na tela): a franqueada define a meta em /franquia → Equipe.
2. Vendedor **sem tipo** (nem MEI nem CLT) também fica em zero.
3. Só conta venda **paga**. Proposta aceita sem pagamento não gera comissão.

### …o fechamento da franquia não deixar aprovar

É esperado: o fechamento fica travado ("Base não verificada") até a NF da MobiMedical e o custo real da LSX serem conferidos.

## Pessoas e acesso

### …precisar criar um usuário novo

Só o dono ou um administrador cria, em **Empresa → Usuários**: papel, empresa (MobiMedical) e, para vendedor de franquia, depois **Empresa → Revendas → adicionar vendedor** como CLT ou MEI. Roteiro: [Operação diária, item 2](../empresa/operacao-diaria.md).

### …uma pessoa da diretoria não enxergar uma tela

Papel, capacidade e chave da empresa precisam bater (veja [EVA Flow](eva-flow.md#tres-camadas-de-permissao)). Se a pessoa tem duas empresas, confira se a empresa selecionada é a MobiMedical.

### …o dono ficar fora e algo só ele pode fazer

Consulte [Decisões pendentes](decisoes-pendentes.md): está tudo listado num lugar. O que é efeito externo (ligar fornecedor, deploy, secret) **espera** o dono ou o segundo dono, quando houver. Não contorne travas.
