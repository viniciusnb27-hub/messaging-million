# Revisão das APIs LSX / MobiMedical

Data: 2026-09-05. Código examinado: `01ae3a139267583c946f3f483a9ac404a81bf50c`.
Fonte externa: documentação autenticada em https://portal.mobimedical.com.br/painel/api/ examinada nesta conversa, incluindo o contrato de PA fornecido pelo usuário. Não representa teste real de cada endpoint.

## Resultado

O runtime Node 24.19.0 está disponível no bundle do Codex. Incluindo o diretório `dependencies/node/bin` no PATH do processo, o runner `scripts/eden/eva-final-business-operating-system.sh check` passou, incluindo formato. Nenhuma instalação global foi necessária. Esse resultado não é certificação de uma implementação nova.

Existem 13 adaptadores de 17 endpoints. Presença de adaptador não comprova integração operacional, publicação ou efeito real. O patch `mobimedical-handoff-sources/legacy-lsx-unmerged.json` é referência histórica e não faz parte do runtime.

## Inventário individual

| Endpoint                              | Código atual                              | Melhoria para EVA/MobiMedical                                                                                                                                            |
| ------------------------------------- | ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| POST create-patient                   | Adaptador e chamadas no process-message   | Provisionamento a partir da identidade canônica EVA; correlação durável; evitar cadastro repetido. Decidir envio de boas-vindas na comunicação MobiMedical (`no_email`). |
| POST login-patient                    | Adaptador; link enviado pelo fluxo legado | Reservar para acesso geral autenticado; PA tem endpoint próprio direto. Link é credencial de sessão.                                                                     |
| PUT/PATCH update-patient              | Adaptador e chamada no fluxo de cadastro  | Sincronizar plano, validade e dependente, com autorização e recibo. Nomes dos campos de cartão/plano diferem de create.                                                  |
| POST toggle-patient-status            | Adaptador sem caller localizado           | Aplicar suspensão/restauração conforme política aprovada; requer permissão habilitada na clínica. Estado já aplicado pode responder 400: reconciliar antes de repetir.   |
| GET filter-patients                   | Adaptador sem caller localizado           | Conferência de vínculo e recuperação de provisionamento; paginação de até 50 registros; retorno mínimo autorizado.                                                       |
| GET consultation-history              | Adaptador sem caller localizado           | Reconciliar consulta e retorno da sessão; apenas estado operacional necessário no CRM, sem replicação ampla de prontuário.                                               |
| GET scheduling/specialties            | Adaptador usado pelo process-message      | Alimentar catálogo real de especialidades. Distinguir preço do fornecedor de preço comercial aprovado da EVA.                                                            |
| POST scheduling/business-days         | Adaptador usado pelo process-message      | Mostrar dias reais; enviar identificação do beneficiário resolvida no servidor quando aplicável.                                                                         |
| POST scheduling/available-times       | Adaptador com callers legado e governado  | Mostrar horários reais e preservar rechecagem imediatamente antes da confirmação.                                                                                        |
| POST scheduling/doctors               | Adaptador sem caller localizado           | Seletor de médico com distinção entre médico real e opção genérica; transportar is_real para is_real_doctor.                                                             |
| POST scheduling/create-consultation   | Chamadas governada e legado               | Unificar escritor na autoridade EVA com reserva atômica e reconciliação. patient_link é acesso à consulta, não cobrança.                                                 |
| POST create-emergency-consultation    | Ausente no adaptador atual                | Prioridade: PA direto com autenticação automática e retorno external_url. Reaproveita PA em andamento.                                                                   |
| POST scheduling/update-payment-status | Adaptador sem caller localizado           | Projeção do pagamento confirmado pela EVA. Não cria cobrança, recebimento, estorno nem lançamento contábil.                                                              |
| POST create-tag                       | Adaptador usado no cadastro de teste      | Organização operacional do provisionamento. Não usar tag como autoridade de pagamento ou cobertura.                                                                      |
| PUT/PATCH update-tag                  | Ausente                                   | Administração central de classificação com autorização. Prioridade posterior à jornada clínica.                                                                          |
| DELETE delete-tag                     | Ausente                                   | Administração com avaliação de impacto nas classificações existentes.                                                                                                    |
| GET patient-tags                      | Ausente                                   | Catálogo central; evitar IDs de classificação digitados manualmente.                                                                                                     |

## Acesso direto de pronto atendimento

Contrato confirmado: `create-emergency-consultation` recebe CPF e retorno opcional, cria/reaproveita PA e devolve `magic_link`, `consultation_code`, `created`, `expires_at` e `external_url`. O link autentica e abre a tela de atendimento. Não é necessário extrair um segundo link para esse fluxo documentado.

A implementação deve resolver beneficiário e plano no servidor, exigir cobertura PA e credencial privada, controlar concorrência e registrar referência/resultado. O retorno deve ser HTTPS configurado pela EVA. `status=FINISHED` recebido na URL não é prova; reconciliar com a clínica.

O link do PA não expira por tempo: vale enquanto a consulta estiver em andamento. Uma autorização temporária da EVA não revoga automaticamente um link LSX já emitido. O navegador necessariamente recebe o destino ao redirecionar; não prometer que a URL jamais chega ao navegador. Evitar armazenamento/logs/mensagens do link clínico e adotar cache desabilitado e política de referrer adequada.

Uma entrada MobiMedical com redirecionamento automático pode eliminar segundo login. Identidade visual, domínio final, permissões de câmera/microfone, cookies e retorno devem ser comprovados no teste de navegação. Não garantir experiência incorporada ou invisibilidade do fornecedor só com base no magic link.

## Financeiro e produto

Finance V11 continua como autoridade; confirmação do provedor de pagamento alimenta reconciliação e direito de uso. Atualização clínica deve sair de evento durável, com repetição controlada e erro explícito. Não criar segunda cobrança a partir de patient_link ou da área financeira LSX.

No painel examinado havia Plano Casal, ID 56, limite de um dependente. Esse registro não comprova correspondência dos demais produtos comerciais EVA. Mapear cada oferta aprovada para cobertura clínica, dependentes e validade. A API permite criar dependente sem CPF, mas a jornada documentada de PA usa CPF: confirmar esse caso antes de liberar beneficiários sem identificador compatível.

## Pendências de execução

1. Corrigir a classificação de patient_link como pagamento em process-message e SimulatorPage.
2. Implementar PA e entrega de sessão autenticada, inclusive criação/vínculo canônico do paciente e tratamento de resultado desconhecido.
3. Conectar o portal do paciente e o retorno, validar visual e acesso em navegador.
4. Convergir agenda/médicos no fluxo governado e fechar escritor legado.
5. Conectar pagamento confirmado a cobertura e espelho clínico com recibos.
6. Incorporar reconciliação paginada, administração de estado e tags conforme prioridade.

Nenhum paciente ou atendimento foi criado nesta revisão. Nenhuma chamada financeira ou deploy foi executado. A implementação da sessão continua pendente; este documento é a revisão e a sequência de execução, não evidência de entrega funcional.
