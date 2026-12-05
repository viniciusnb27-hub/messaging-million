# Portal MobiMedical: publicação verificada em 2026-10-08

SHA publicado em `origin/main`: `9e2425305e366cb67903aac86f637095184db435`.

- PR #409 integrado somente após checks terminais bem-sucedidos do candidato `f6b27c5d14ba8e99a44adafecc9ba7eb86e0d6f8`.
- CI de main/push `37692730312`: SUCCESS.
- Preview `37730526289`: SUCCESS; exatamente sete migrações do manifesto `eva-patient-plan-checkout-release-20261007.json`.
- Apply `37730689652`: SUCCESS. Recibo pós-apply: zero migrações pendentes no escopo.
- `/readyz` da CRM e `/releasez` do paciente: HTTP 200 e header `x-eva-release` igual ao SHA publicado.
- Containers `eva-production-9e2425305e36` e `eva-scheduler-9e2425305e36`: healthy.

## Inventário de funções

Somente seis versões mudaram no artefato antes/depois da publicação:

| Função                              | Versão anterior | Versão publicada |
| ----------------------------------- | --------------- | ---------------- |
| asaas-webhook                       | 18              | 19               |
| eva-clinic-emergency-session        | 22              | 23               |
| asaas-payment-inbox-worker          | 17              | 18               |
| eva-finance-mobimedical-plan-offers | 10              | 11               |
| eva-clinic-patient-onboarding       | 10              | 11               |
| eva-patient-plan-checkout           | ausente         | 1                |

Todas ACTIVE. JWT preservado; webhook e worker interno continuam com seus controles próprios. Nenhuma outra função foi podada ou publicada.

## Catálogo confirmado pela sessão C-Level e pelo banco

As alterações comerciais foram feitas na interface autenticada; não houve substituição da sessão C-Level por service role.

| Plano      | Mensalidade | Vidas | LSX | Aprovação comercial                  | Vínculo catálogo                     |
| ---------- | ----------- | ----- | --- | ------------------------------------ | ------------------------------------ |
| Individual | R$39,90     | 1     | 203 | 022fedae-1ea1-44cd-b9d2-36aa2b7370e2 | 554a8a81-e6d5-4b9d-ac6d-e2dd52c12cc1 |
| Duplo      | R$59,90     | 2     | 204 | 4f2a371a-e209-4701-bb68-6f6a83a6a2e5 | d5fa62aa-a003-4bc8-8de6-c0087a894364 |
| Familiar   | R$89,90     | 3     | 206 | 9af0e16a-b6ab-4415-9919-26adc94503d3 | 52fa0d5d-84aa-42ef-95e4-1283025b5cc1 |

Consulta somente leitura confirmou os três termos `mobimedical-20261007-v2`, ofertas ativas e `binding_approved=true`. Familiar é nova oferta; a oferta histórica R$99,90 e contratos antigos não foram reprecificados.

## Limites desta prova

Publicação e aprovação do catálogo não são pagamento, cobertura ou consulta concluída. Não houve emissão/cancelamento de cobrança real, criação de paciente LSX, consentimento médico automático nem ativação financeira.

Verificação somente por presença/booleano no scheduler publicado confirmou:

- inbox worker desativado;
- segredo interno ausente;
- autorização scoped ausente;
- sincronização financeira clínica desativada.

O complemento de isolamento/ativação está em branch separado `codex/patient-finance-activation-20261007` e ainda não integra esta publicação. Sua autorização humana foi recebida; implementação, certificação e provas operacionais continuam separadas.

A documentação administrativa LSX exige a opção "Permitir que a clínica inative pacientes", controlada pelo administrador do sistema, para `toggle-patient-status`. A documentação e uma sessão administrativa não comprovam que essa permissão está habilitada. As telas de configurações e pedidos de inativação consultadas não forneceram prova verificável desse flag. Não foi alterado nenhum paciente para testar a permissão.

Uma jornada autenticada de paciente, P.A. e pagamento real ainda precisa ser iniciada pelo usuário após liberação dos gates correspondentes.
