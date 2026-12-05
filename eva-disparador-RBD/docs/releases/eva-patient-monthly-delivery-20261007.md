# MobiMedical: entrega mensal do portal do paciente

## Escopo de código

- Cadastro nativo do paciente e PIN permanecem separados do cadastro LSX.
- O primeiro P.A. autenticado e consentido provisiona a Degustação LSX 207.
- Individual: R$39,90/mês, LSX 203, sem dependentes.
- Duplo: R$59,90/mês, LSX 204, um dependente.
- Familiar: R$89,90/mês, LSX 206, dois dependentes. Não reprecificar contratos históricos.
- Contratação mensal PIX usa a autoridade financeira canônica EVA e o identificador imutável da assinatura Asaas. Criar cobrança não concede cobertura.
- Somente recebimento canônico confirmado concede cobertura ao titular e aos dependentes vinculados. CPF de dependente ocupa um slot do contrato, sem nova cobrança.
- Sincronização LSX atualiza plano, validade e tags gerenciadas Pagante, Atrasado, Cancelado e Degustação, preservando tags não gerenciadas.
- Resposta ambígua de provisionamento exige reconciliação somente por leitura, com identidade e lease próprios. Não repetir criação cegamente.
- Histórico LSX autenticado encerra a tentativa de P.A. FINISHED exige identificação do médico e cronologia. CANCELED não prova consulta realizada. Retorno do navegador não é autoridade clínica.
- Encerramento da tentativa gratuita retira a permissão LSX 207 sem inventar um contrato financeiro cancelado.

## Publicação e ativação são gates diferentes

O manifesto `docs/eden/specs/eva-patient-plan-checkout-release-20261007.json` lista sete migrações aditivas e seis funções. A sexta função é o controle administrativo de planos já existente: permite anexar os termos canônicos do paciente a uma oferta comercial previamente aprovada, com ator autenticado C-Level e recibo próprio. Não reaprova, reprifica ou estende a validade histórica da oferta. Publicar somente um SHA exato em `origin/main`, após CI terminal bem-sucedido e dry-run remoto do escopo. Não usar `--include-all`, podar funções, alterar outras migrações ou contornar proteção de merge.

Este release não modifica segredos, conexões do provedor, ambiente ou scheduler. A ativação financeira exige separadamente as evidências do fluxo Finance V11:

1. Uma conexão webhook Asaas de produção, autorizada para a empresa/conta correta.
2. Gateway LIVE e conta associada à mesma empresa, com evidência de associação legal.
3. Segredo interno do worker presente nos lados necessários, sem exposição de valores.
4. Ofertas ativas aprovadas com comando/evento e hashes de identidade/oferta.
5. Reconhecimento de venda real pelo C-Level autenticado; não substituir sessão do aprovador por service role ou por um ID histórico.
6. Autorizações de checkout e sincronização clínica limitadas à MobiMedical; flags globais de outros produtos permanecem inalteradas.
7. Permissão LSX para inativação quando necessário. Um HTTP 403 não autoriza contorno.

O avaliador `scripts/finance-production-readiness.mjs` com JSON local é assessment-only: não usar um documento fabricado como prova de READY.

## Limitação operacional identificada

A descrição atual do Familiar no seletor e no template de texto da biblioteca de voz foi alinhada a titular + dois dependentes. O seed persistido e os áudios históricos de voz pertencem ao domínio separado `product_voice_response_library`; este release não os reescreve nem os renderiza. Retirar o seed antigo de quatro pessoas e preparar uma nova versão draft/pending exige o fluxo e a aprovação próprios de voz. Não ativar esse áudio antigo como descrição da oferta atual.

O comando local de cancelamento de assinatura retorna `providerCancellationPending: true`. Ainda não existe neste candidato um adaptador de cancelamento externo Asaas. Não apresentar esse comando como interrupção confirmada da recorrência, nem liberar um botão de cancelamento que alegue confirmação externa. O encerramento externo precisa de seu próprio comando/outbox, validação do subscription/customer/externalReference, recibo e reconciliação de resultado ambíguo. Nenhum cancelamento real foi feito durante os testes.

## Homologação real

Depois da publicação e ativação comprovadas, o usuário inicia o ciclo real: cadastrar paciente, confirmar PIN, aceitar os termos clínicos e entrar no P.A.; contratar o plano escolhido; pagar no checkout; aguardar confirmação canônica; cadastrar CPF(s) de dependente; dependente conclui seu próprio cadastro e recebe cobertura pelo mesmo contrato. Não gerar cobrança real de teste ou aceitar consentimento médico automaticamente.

Uma página acessível, link de P.A., cobrança emitida ou pagamento ainda pendente não comprovam o ciclo completo. Registrar SHA ativo, versões de funções, resultado do dry-run/apply, confirmação do webhook e jornada autenticada separadamente.
