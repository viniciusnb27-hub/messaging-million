# Nota fiscal automática (NFS-e) pela BrasilNFe

Estado: pronta e **desligada**. Nada é emitido até o dono colar o segredo, preencher a configuração fiscal e ligar a flag. Este documento é o passo a passo.

## O que ela faz

- Cada pagamento confirmado do Asaas de um cliente **PAGANTE** gera uma nota de serviço (NFS-e), uma por pagamento. É nota na entrada do dinheiro (decisão do dono, 26/10): todo pagamento confirmado de quem paga gera nota, inclusive de quem atrasou depois (pagou outubro e atrasou novembro: recebe a nota de outubro, mesmo se hoje estiver INADIMPLENTE, SUSPENSO ou CANCELADO). Regra em `private.eva_nfse_payer_eligible` (#865, migration 20261026650000).
- Nunca emite para **CORTESIA**, **DEGUSTACAO**, **DEPENDENTE** nem para valor zero.
- Pagamento anterior à data de início configurada nunca gera nota.
- Pagamento estornado ou cancelado no Asaas cancela a nota (se já emitida) ou descarta a nota que ainda não saiu.
- Se a resposta da BrasilNFe não chega (queda, demora), a fila **consulta antes de emitir de novo**, para não duplicar a nota.
- O e-mail automático da BrasilNFe ao cliente fica desligado (`EnviarEmail=false`); mandar a nota ao cliente é uma decisão à parte.
- Escopo de hoje: pagamentos da MobiMedical (o status do cliente vem de `eva_client_status`).

## Onde ver e configurar

Financeiro, Notas fiscais (`/financeiro/notas-fiscais`), com atalho no hub da Diretoria. A tela mostra o resumo, a lista (situação, número, motivo), os botões **Baixar PDF**, **Baixar XML** e **Reemitir** (nota com erro) e a **Configuração fiscal**:

| Campo                             | O que colocar                                                                                          |
| --------------------------------- | ------------------------------------------------------------------------------------------------------ |
| CNPJ do prestador                 | CNPJ da empresa que emite (14 números)                                                                 |
| Inscrição municipal               | A da prefeitura                                                                                        |
| Código do serviço                 | Item da lista de serviços (LC 116), 4 a 6 números. Confirme com o contador qual vale para telemedicina |
| CNAE                              | 7 números                                                                                              |
| Código de tributação do município | Opcional; só algumas prefeituras pedem                                                                 |
| Município da prestação            | Código IBGE (7 números)                                                                                |
| Alíquota de ISS (%)               | Ex.: 3 ou 3,5                                                                                          |
| Regime tributário                 | Simples Nacional, MEI, Lucro presumido ou Lucro real                                                   |
| Descrição padrão do serviço       | Texto de telemedicina que sai em toda nota                                                             |
| Ambiente                          | **Homologação** (teste, sem valor fiscal) ou **Produção** (nota real). Começa em Homologação           |
| Emitir a partir de                | Data de início. Pagamentos anteriores nunca geram nota                                                 |

O CNPJ do prestador fica registrado para conferência; quem identifica a empresa na BrasilNFe é o segredo (token) abaixo.

## Como o dono cola o segredo

O token da BrasilNFe (painel da BrasilNFe, página de Autenticação) **nunca entra no repositório, na tela ou no banco**. Ele vai só nos segredos das Edge Functions do Supabase:

1. Supabase, projeto de produção, **Edge Functions**, **Secrets** (ou `supabase secrets set --project-ref cuzhggjtfamlhdvbzafj BRASILNFE_TOKEN=...`).
2. Nome: `BRASILNFE_TOKEN`. Valor: o token. Vale a partir da próxima execução; não precisa reimplantar.
3. Para trocar o token, repita o passo 1 com o novo valor. Para parar, apague o segredo ou desligue a flag.

Quem pede o token é o dono; a Eva e quem programa nunca criam nem recebem o token.

## Ordem para ligar (uma coisa por vez)

1. Publicar o trem com este PR (migration e função `eva-nfse-worker`). Nada muda: a flag nasce OFF.
2. Na tela de Notas fiscais, preencher a **Configuração fiscal** com **Homologação** e uma data de início de hoje.
3. Colar `BRASILNFE_TOKEN` (de **homologação**, se a BrasilNFe der um token separado).
4. No `scheduler.env` da VPS: `EVA_NFSE_WORKER_ENABLED=true` e recriar o container do agendador (reiniciar não relê o arquivo; ver `docs/operations/como-ligar-funcoes-desligadas.md`, seção 0).
5. Ligar a flag, com a empresa MobiMedical (`8669ed16-61bf-41e1-a95a-35d27ea2972e`):

```sql
begin;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_admin_set_feature_flag('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.nfse_emission', true, null, null, null, 'ligar nota fiscal em homologação');
commit;
```

6. Esperar o próximo pagamento real de cliente pagante (ou testar com um pagamento de teste) e conferir na tela que a nota apareceu como **Emitida**, com número e PDF.
7. Só depois de conferir a nota de teste com o contador: trocar o ambiente para **Produção**, colar o token de produção e escolher a data de início.

Para desligar: a mesma chamada com `false` (vale na hora). A fila fica parada; nada é perdido.

## Conferir

```sql
select status, count(*) from public.eva_nfse_invoices group by 1;
select status, phase, attempts, reason_code, reason_message, next_attempt_at
  from public.eva_nfse_invoices order by created_at desc limit 20;
```

- **Pendente**: na fila ou esperando a prefeitura. A fila tenta de novo com espera crescente (2, 4, 8 minutos até 6 horas).
- **Com erro**: o motivo aparece na tela (sem CPF). Corrija a causa (cadastro do cliente, configuração, token) e use **Reemitir**.
- **Cancelada**: pagamento estornado, ou nota cancelada na prefeitura.
- Nota emitida cujo cancelamento a prefeitura recusou fica **Emitida** com o motivo, e a fila tenta de novo em um dia. O financeiro resolve na prefeitura.

## DRE e imposto

A nota emitida se **liga** à provisão de imposto que o DRE já lança (20261026170000): a tela mostra quanto está provisionado, mas a nota **não lança nada novo** no razão. Assim o imposto não conta duas vezes. Estorno continua devolvendo a provisão pelo caminho que já existe.

## Segurança e privacidade

- CPF/CNPJ do tomador: lido do cadastro financeiro na hora de emitir e enviado direto à BrasilNFe; na fila e nos logs só fica a versão mascarada.
- Logs em português (`message`, `code`, `context`), sem token nem documento. A mensagem de erro da prefeitura tem sequências longas de números trocadas por `***`.
- RLS por empresa: ver as notas exige a capacidade financeira da empresa; alterar a configuração e reemitir exigem gerir o financeiro.
- Área sensível (financeiro e fiscal): revisão humana antes de ligar.

## Pontos a confirmar em homologação

A documentação pública da BrasilNFe deixa em aberto: o significado exato do `Status` por nota, o código de cancelamento aceito por município, se a prefeitura exige o endereço do tomador (hoje o cadastro financeiro não guarda endereço) e o mapeamento do regime (Simples Nacional enviado como `RegimeEspecialTributacao=6`, MEI como 5). Se a prefeitura recusar por esses motivos, a nota fica **Com erro** com o motivo na tela.

## Peças

- Migration `20261026410000_eva_nfse_brasilnfe.sql`; teste `supabase/tests/database/eva_nfse_brasilnfe.test.sql`.
- Adaptador `supabase/functions/_shared/providers/brasilnfe.ts` (emitir, consultar, cancelar, baixar PDF/XML; real e falso); worker `supabase/functions/_shared/nfse-worker.ts`; função `supabase/functions/eva-nfse-worker`.
- Tela `src/pages/v11/NfseV11Page.tsx`; testes `tests/unit/providers-brasilnfe.test.ts`, `nfse-worker.test.ts`, `nfse-screen-model.test.ts`.
