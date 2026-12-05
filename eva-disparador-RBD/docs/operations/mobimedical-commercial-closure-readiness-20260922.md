# MobiMedical: prontidão para fechamento comercial

Estado: candidato local; não é autorização de produção, configuração, entrega ou cobrança. Não inserir segredo, identificador de cliente ou dado clínico no repositório.

## Separação dos efeitos

O checkout Asaas não depende de `EXTERNAL_EFFECTS` nem `EVA_EXTERNAL_EFFECTS`; ambos permanecem `false` para preservar a fronteira fail-closed do LLM privado. A emissão exige `EVA_ASAAS_CHECKOUT_ENABLED=true`, autorização JSON estrita no cofre/runtime para o par exato empresa/produto retornado pelo contexto protegido do contrato, billing MobiMedical habilitado e auditado, oferta aprovada/vigente, configuração Asaas `live` e única conexão de produção mapeada. Configuração ausente, malformada, duplicada, não autorizada ou ambígua bloqueia antes de criar intent ou chamar provider.

## Callback de término clínico

O callback assinado aceita pedido confirmado, vínculo permanente do handoff e referência de provider persistida; em uma transação marca o appointment como `completed`, grava recibo e registra comando/evento. Replay só é aceito se handoff, pedido, referência, hash e instante de término forem idênticos. Referência errada não grava recibo nem trava replay. O endpoint requer `EVA_CLINIC_COMPLETION_WEBHOOK_SECRET` somente no cofre e HMAC de `timestamp.rawBody`; não retorna dados clínicos nem emite OTP, cria usuário ou muda credencial.

## Evidências antes de canário

Provar no SHA publicado migration e Functions no manifesto, `/readyz` e `/releasez` correspondentes, rota autenticada de checkout e callback nos contratos previstos. Verificar sem mostrar valores os segredos Asaas, mapeamento tenant/produto, worker e callback; os dois flags globais continuam `false`. Exercitar sinteticamente tenant/produto não autorizado, duplicidade, checkout repetido, `UNKNOWN`, divergência, webhook Asaas duplicado/fora de ordem, HMAC inválido, referência errada e replay correto. `accepted` por provider não é prova de entrega.

## Lacuna específica da PA de urgência

O caminho de PA ativa é `eva_clinic_emergency_sessions`: cria e reconcilia sessão com `COMMIT_PENDING`, `ACTIVE`, `UNKNOWN` e `FINISHED`. Ele não cria `eva_clinic_appointment_requests`, não preenche `appointments` nem produz o recibo assinado consumido pelo callback clínico. Portanto o callback cobre somente jornada agendada/handoff e não prova o fim de PA ativa. Antes de declarar PA entregue, é necessária decisão de produto/integração: correlacionar PA ao ledger de appointment e callback de término, ou definir recibo de conclusão de PA próprio, idempotente e autenticado. Não inferir conclusão de `ACTIVE`, consultation code ou magic link.
