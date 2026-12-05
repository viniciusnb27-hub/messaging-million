# Ativação financeira restrita da MobiMedical

Este complemento é separado do manifesto `eva-patient-plan-checkout-release-20261007.json`, que continua proibindo alterações de ambiente, segredos e scheduler. A publicação daquele manifesto não autoriza executar este fluxo. O complemento precisa de certificação de `main`, publicação da migration/RPC e do worker limitado, publicação do aplicativo/scheduler no mesmo SHA e autorização operacional própria.

Escopo fixo: empresa `8669ed16-61bf-41e1-a95a-35d27ea2972e`, produto `60b8234a-cc43-4976-81ed-2919b3fde541`, uma conexão de produção Asaas. Finance V11, Command Bus e Event Ledger continuam autoridades únicas. O runner não registra aprovação de catálogo, não cria acknowledgement financeiro, não cria conta, webhook, cobrança, assinatura, paciente ou cancelamento de teste.

## Estado do runner e bloqueio externo

O workflow `activate-patient-finance.yml` usa `preflight` por padrão, ambiente protegido `production` e concorrência `eva-production`. A execução lê estado autenticado atual; não recebe JSON de “certificação” ou `signatureVerified=true` como autorização. As credenciais existentes viajam por SSH stdin e ficam em memória. O artefato contém somente escopo, SHA, chaves alteráveis, fases e bloqueios.

A autorização operacional vem do dispatch protegido, do contexto real GitHub consultado na API (repositório `yattatecnologia/eva-disparador`, workflow, SHA, tentativa, ator e responsável pela reexecução), da confirmação `ENABLE_MOBIMEDICAL_FINANCE_ONLY` e da razão específica. O `owner_reference_id` é apenas uma referência C-Level vigente verificada no banco; fornecer esse UUID não autentica o operador nem prova consentimento dessa pessoa. O recibo separa `operatorGitHub`, `ownerApprovalReference` e `operationalAuthorization`. O campo legado `actorUserId` do pacote `runtime_recreate` permanece somente como referência declarativa do owner, conforme o contrato existente: não concede acesso ao banco e nenhum comando de negócio é emitido sob esse UUID. A aprovação de catálogo e o acknowledgement financeiro histórico continuam pré-condições financeiras, nunca autorização para esta nova operação de runtime.

**A ativação real permanece bloqueada por `lsx_inactivation_permission_unverified`.** A documentação autenticada [Ativar/Inativar Paciente](https://portal.mobimedical.com.br/painel/api/) exige que o administrador do sistema habilite “Permitir que a clínica inative pacientes”. O POST de alteração retorna 403 se a permissão estiver desligada. Não há consulta de permissão documentada no material verificado; chamar esse POST para testar alteraria um paciente. O adapter de produção retorna esse bloqueio explicitamente, sem aceitar flag ou documento fornecido pelo chamador como prova. Antes de habilitar a ativação, integrar uma fonte autenticada verificável dessa configuração e certificar o novo SHA. Testes com adapter sintético provam a sequência interna, não a permissão LSX ou a ativação de produção.

O runner também exige um deploy `deploy-production.yml` terminal bem-sucedido de `main` no mesmo SHA, baixa seu artefato `edge-function-inventory-<sha>` e comprova que a versão do worker avançou durante aquele deploy. A identidade/versão desse recibo precisa coincidir com o inventário remoto atual. Artefato ausente/expirado ou drift bloqueia; a consulta requer o CLI `gh` no VPS. `readyz`, CI e a presença da RPC limitada não substituem esse recibo. Nenhuma ativação é declarada concluída neste pacote.

## Evidência e ordem

O preflight verifica `main` atual via GitHub, último CI terminal bem-sucedido do SHA, checkout imutável, `readyz` com cabeçalho exato, containers web/scheduler saudáveis no SHA e C-Level com capability financeira vigente. A RPC `eva_mobimedical_finance_activation_preflight` verifica os controles atuais de Finance V11: catalogue vigente 3990/5990/8990, receipts de aprovação, acknowledgement financeiro existente, identidade legal, configuração clínica e worker limitado. A RPC não atesta a conta externa.

A conta externa é consultada com a credencial existente no Vault: `GET /v3/myAccount`, [dados comerciais](https://docs.asaas.com/reference/recuperar-dados-comerciais) e [webhooks](https://docs.asaas.com/reference/listar-webhooks). O accountRef precisa coincidir com uma identidade da conta lida com a mesma credencial: `id` de `/v3/myAccount` (hoje vem nulo), o walletId único de `GET /v3/wallets` ou o número `conta-dígito` de `GET /v3/myAccount/accountNumber`. O CNPJ precisa coincidir com a identidade legal verificada pela EVA. O webhook precisa ser único para a URL EVA, ativo, não interrompido e ter PAYMENT_RECEIVED, PAYMENT_OVERDUE, PAYMENT_REFUNDED e PAYMENT_DELETED. Se o Asaas devolver o `authToken`, ele precisa ser exatamente o token do runtime; hoje o Asaas não devolve (vem nulo), e o recibo registra `providerWebhookTokenProof: provider_hides_token` — o primeiro evento aceito pelo `asaas-webhook` é a prova, e token errado é recusado lá sem efeito. Lista truncada, token devolvido diferente ou referência não reconciliada bloqueiam; o runner não inventa nem instala uma conexão.

Quando todos os gates externos tiverem implementação verificável, a sequência interna é:

1. Revalidar SHA, autoridade financeira e fingerprints dos arquivos e segredos.
2. Preparar os consumidores: mapping Asaas, segredo compartilhado do inbox, autorização empresa/produto/conta, inbox e sincronização clínica limitada.
3. Persistir backup recuperável e configuração host antes de escrever Edge; verificar digests Edge e recarregar pelo mecanismo existente de recriação do mesmo SHA. Verificar valores efetivos em web/scheduler.
4. Somente depois, habilitar a autorização checkout empresa/MOBIMEDICAL e seu switch, repetir readback e recarga.
5. Gravar recibos incrementais sem valores de segredos. Nenhuma chamada de cobrança ou mutação LSX é realizada pelo runner; habilitar consumidores permite seus efeitos normais autorizados.

Autorizações desabilitadas de outros escopos são preservadas. Outros escopos já habilitados causam bloqueio porque ligar um switch global os ativaria. Credencial Edge sem cópia host recuperável causa bloqueio, nunca rotação silenciosa.

## Concorrência, repetição e falha parcial

Os arquivos são verificados antes da substituição e os segredos são comparados por digest antes/depois de cada fase. A API de segredos Supabase não oferece compare-and-swap transacional: a concorrência global do workflow serializa os writers gerenciados e a rechecagem detecta drift, mas um administrador externo ainda pode competir. Não há alegação de atomicidade distribuída.

Os recibos são append-only por SHA e as fases repetidas preservam os mesmos segredos. Antes de substituir arquivos, o runner persiste um journal privado de intenção com SHA, escopo, fingerprints dos arquivos e digests de segredos, sem seus valores. Uma interrupção após `HOST_STAGED` deixa o material recuperável no host. A retomada só aceita a divergência prevista se o arquivo atual e todo o inventário Edge corresponderem exatamente ao estado anterior ou pretendido daquele journal. Divergência fora desse conjunto bloqueia e exige reconciliação. Uma repetição já concluída verifica os containers e não repete a escrita Edge nem a recarga. Não há rollback automático, rotação ou repetição cega. O arquivo de backup permanece privado para recuperação investigativa, não é alvo automático de restauração.

Verificação local: `node --test tests/unit/patient-finance-activation.test.mjs`. Os testes cobrem escopo cruzado, ambiguidade de conta, drift, acknowledgement ausente, LSX sem prova, segredo Edge irrecuperável, falha parcial, repetição e ordem consumidores → checkout. CI obrigatório e provas remotas permanecem separados.
