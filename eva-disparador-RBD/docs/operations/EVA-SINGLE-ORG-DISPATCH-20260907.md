# EVA única e correção do inventário de disparos

## Decisão do proprietário

Em 2026-09-07 o proprietário determinou que a EVA não opere como plataforma
multiempresa independente: os registros existentes são preservados como unidades
e produtos da organização EVA. A seleção manual deixa de fazer parte do acesso.
Não há exclusão, fusão de cadastros ou remoção das chaves `empresa_id`.

O alcance administrativo entre unidades é reservado ao dono C-Level único já
auditado pelo sistema. Vendedores, clientes e demais membros continuam sujeitos
ao vínculo, perfil ativo e autorização específica. A mudança de contexto não
habilita canais, efeitos externos, pagamentos ou benefícios clínicos.

## Incidente e correção

O inventário ativo do agente continha um dispositivo atribuído à mesma unidade,
mas criado por outro usuário. Os dois executores descartavam esse dispositivo
pelo criador antes de avaliar sua saúde. A seleção passa a usar a atribuição
ativa do inventário, preservando o vínculo ativo do agente.

A reserva final valida novamente campanha, contato e claim, agente, atribuição,
dispositivo conectado, circuito, autorização de destino e capacidade diária.
Uma lease persistente bloqueia reenvio da mesma entrega e movimentações do
inventário enquanto o resultado estiver reservado ou desconhecido. Rejeições
liberam capacidade uma única vez, no dia originalmente reservado. Uma
confirmação mantém o consumo; um resultado desconhecido exige reconciliação.

O executor persistente conserva também o bloqueio original de efeito por
agregado e seu recibo. A lease de dispositivo não substitui essa autoridade.
Nenhum novo UUID autoriza repetir uma entrega já confirmada ou ambígua.

## Teste externo limitado

A autorização externa existente abrange somente os sete contatos da campanha
`71560fc0-ce9d-455d-bf30-0eeb1a526ffc`. A renovação exige os mesmos sete destinos,
todos pendentes e sem uso, tentativa de transporte ou reserva anterior. Não
zera contadores, não aumenta tentativas e não habilita disparo global.

## Validação e publicação

Os testes de unidade cobrem atribuição ausente, autorização negada, capacidade,
replay confirmado/desconhecido e fencing do claim. O runner
`scripts/verify-device-dispatch-lease-local.mjs` verifica o contrato SQL em banco
local sintético. A migração de contexto precede a migração de lease.

Esta decisão e o código local não comprovam publicação nem envio. A conclusão
exige testes completos, CI terminal do SHA final, migrações e funções revisadas,
publicação do aplicativo e recibos do teste externo limitado.

## Clínica

O produto MobiMedical, a credencial administrativa existente e as funções
clínicas não substituem a configuração do produto. O diagnóstico de readiness
é autenticado, administrativo e somente leitura; distingue configuração,
credencial, controle de efeitos reais e retorno aprovado. Não cria consultas,
pagamentos, benefícios ou pacientes e não é, por si só, prova de venda real.

A ativação operacional tem workflow separado, com confirmação explícita,
preflight do SHA publicado, configuração exata do produto/agente e ausência de
solicitações clínicas anteriores. Define apenas o controle de efeitos clínicos
e a origem/rota de retorno da EVA; não cria paciente, consulta ou cobrança. O
resultado ainda precisa ser conferido pelo diagnóstico autenticado e pelo teste
real autorizado.
