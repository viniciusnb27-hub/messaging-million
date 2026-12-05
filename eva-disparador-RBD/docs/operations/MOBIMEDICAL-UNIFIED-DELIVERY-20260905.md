# Entrega unificada EVA / MobiMedical / Academy

Base: `01ae3a139267583c946f3f483a9ac404a81bf50c`. Autorização: usuário solicitou incorporar todas as recomendações LSX ao trabalho anterior e implementar com multiagente. A autorização anterior de produção permanece; não é necessário pedi-la novamente. Dados de teste e regra financeira não podem ser inferidos dessa autorização.

## Escopo e ownership desta rodada

- Root: integração, revisão, correção da mensagem de agendamento e verificação do conjunto.
- Terra: adaptador HTTP MobiMedical e testes de contrato.
- Trabalho pré-existente em `.artifacts/` preservado.
- Nenhuma chamada clínica ou financeira executada nesta rodada.

## Alterações locais efetivas

- Quatro adaptadores adicionados: pronto atendimento, atualizar tag, excluir tag e listar tags. Cobertura do adaptador: 17/17 endpoints documentados. Não significa 17 fluxos conectados à UI.
- Resposta PA validada: magic_link com origem HTTPS aprovada, código de consulta, created booleano e expires_at null. Rejeita resposta inválida sem devolver conteúdo bruto no erro de validação. Não busca o endereço de sessão.
- Mensagem de agendamento compartilhada entre runtime e simulador: não transforma patient_link em cobrança, não inclui o link de sessão e não promete preço promocional derivado do preço clínico.
- Node 24.19.0 do bundle funciona ao adicionar `dependencies/node/bin` ao PATH do processo. Não houve instalação nem mudança global do Mac.

## Incorporação do trabalho anterior

Manter as alterações já presentes na branch para Academy, Lead Vault, inbox Asaas, replay/claim clínico, campanha, inbound, comissão e controle comercial. O recibo comercial posterior ao handoff já registra a correção de atribuição; não repetir o finding antigo como se ainda não tivesse patch.

Fontes de continuidade:

- `MOBIMEDICAL-REMOTE-CONTINUATION-20260905.md`: histórico de implementação e validação; seus estados remotos e pendências precisam de reconciliação atual.
- `lsx-api-flow-review-20260905.md`: inventário das 17 APIs antes desta rodada.
- `mobimedical-finance-wiring-contract-20260904.md`: autoridade financeira e conexões ainda ausentes.
- `eva-commercial-scope-receipt-20260905.md`: correção comercial já preparada.

## Trabalho ainda necessário para a entrega funcional única

| Frente                      | Critério de conclusão                                                                                                                     |
| --------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Identidade clínica          | Cadastro EVA canônico, vínculo LSX verificado e identificador resolvido no servidor; nenhum CPF livre decide beneficiário.                |
| Sessão PA                   | Comando autenticado com cobertura PA, concorrência/resultado desconhecido, chamada do novo adaptador e entrega à rota do paciente.        |
| Portal e retorno            | Entrada automática, identidade visual MobiMedical, câmera/microfone e retorno verificados; retorno reconciliado no servidor.              |
| Agenda                      | Catálogo real, escolha do médico real/genérico e um único caminho governado de confirmação.                                               |
| Financeiro                  | Conta/empresa autenticadas, evento durável, lançamento canônico, benefício segundo política aprovada e atualização clínica reconciliada.  |
| Planos/dependentes          | Correspondência entre ofertas EVA aprovadas e planos LSX; validade/quotas/dependentes comprovados, inclusive caso sem CPF.                |
| Academy                     | Preservar conteúdo e critérios existentes; comprovar acesso por perfil e continuidade da fonte oficial.                                   |
| Demais correções anteriores | Certificação integrada dos achados já corrigidos; revalidar pendências de campanhas/inbound/Lead Vault contra código e evidências atuais. |
| Produção                    | Candidato único, CI, migrations forward/Functions, deploy e SHA em readyz, mais jornadas autenticadas. Campanhas pausadas.                |

## Decisão de acesso e informação pendente

O usuário definiu: uma consulta teste grátis; depois de utilizada, as próximas dependem do registro do recebimento. Para Asaas, a implementação deverá distinguir `PAYMENT_RECEIVED` de `PAYMENT_CONFIRMED`: confirmação isolada não libera o benefício pago. Essa decisão substitui a pergunta anterior ainda aberta neste documento; não significa que o runtime já a aplique.

A gratuidade precisa de reserva atômica e consumo reconciliado, sem duplicação por cliques concorrentes, retries ou reabertura de consulta em andamento. Resultado desconhecido do fornecedor não pode devolver automaticamente a gratuidade. Quotas, cobertura e validade dos planos pagos continuam seguindo a autoridade de produto existente; não inferir acesso ilimitado de um recebimento.

Ainda não foi fornecida uma identidade de paciente autorizada para o canário real. Nenhuma identidade fictícia deve ser criada em produção para substituir essa informação.

### Retomada após pausa

- Configuração local do Codex verificada como TOML válido com `features.context_management.experimental_mode = true`; carregamento pelo aplicativo não comprovado.
- SHA base preservado: `01ae3a139267583c946f3f483a9ac404a81bf50c`; alterações locais anteriores preservadas.
- Nove suítes clínicas/Asaas reexecutadas: 69 testes aprovados, com fornecedor simulado. Não constitui teste clínico ou financeiro real nem evidência de deploy.

### Rodada Terra/Luna — preparo pré-deploy

- Política pura de acesso implementada e revisada em `clinic-access-policy.ts`: escopos coincidentes, sessão ativa, reserva obrigatória do teste e recebimento com benefício válido para acesso pago. Ainda não conectada a um executor ou claim de gratuidade no banco.
- Testes do entrypoint real do catálogo e da seleção de médico ampliados. Verificação integrada: 270 arquivos / 1.300 testes aprovados; TypeScript e build aprovados.
- Claim de agendamento existente validado em PostgreSQL isolado, incluindo concorrência e permissões. Não confundir com implementação da reserva gratuita.
- Recibo completo, cápsula reconciliada e bloqueios: `mobimedical-clinic-access-receipt-20260905.md`. Identidade canônica, sessão PA, cadeia financeira e certificação do candidato final continuam impedindo declarar a plataforma pronta para deploy funcional completo.

## Limites do resultado

### Atualização posterior: runtime PA e ingresso financeiro

Continuação mais recente: `mobimedical-runtime-receipt-20260905.md`. Agora existe endpoint PA com reserva durável e ingresso Asaas autenticado para inbox; CPF livre foi removido do commit de agendamento. A suíte final passou com 1.326 testes. Esses avanços substituem os trechos anteriores que dizem não existir endpoint Asaas ou claim PA, mas **não** significam que provisionamento, tela/retorno, processador financeiro ou produção estejam concluídos. Há perguntas de mapeamento comercial e paciente canário pendentes.

### Atualização: catálogo conectado e verificação remota

- CI `33981968970` do SHA base terminou em SUCCESS, incluindo migrations/pgTAP, cobertura, E2E e build; deploy-staging foi SKIPPED. Não certifica o diff local posterior.
- Criada e registrada no inventário, config e manifesto de publicação a Function `eva-clinic-catalog`. Ela autentica, verifica snapshot de empresa/produto/beneficiário e a empresa do agente antes de obter credencial. Consulta especialidades, dias, horários e médicos. Respostas mínimas não incluem preço do fornecedor nem credencial.
- Portal Minha Saúde conectado ao catálogo: seleção real de especialidade/data/hora/médico, carregamento/erro/vazio e limpeza das seleções dependentes. Cache identificado pelo usuário e beneficiário. O botão continua registrando solicitação; não é confirmação nem sessão PA.
- Backend de confirmação verifica médico no catálogo atual e deriva `is_real_doctor` no servidor antes de claim. Médico inexistente/ambíguo ou sem classificação é rejeitado.
- Verificação conjunta: 9 suítes / 69 testes PASS. Preflight do pacote PASS, agora com 30 Functions. Testes usam provider simulado.
- Consulta somente leitura ao projeto Supabase `cuzhggjtfamlhdvbzafj`: produto MOBIMEDICAL existe; configuração clínica ausente; zero benefícios; zero bindings MobiMedical ativos verificados. Não houve alteração remota.
- Revisão financeira atual confirmou: não existe endpoint Asaas publicado no código desta branch, autenticador de conta/empresa implementado, processamento da inbox em ledger ou política runtime de liberação clínica. A inbox permanece PENDING_PROCESSING.

Estes fatos impedem declarar o sistema pronto para cliente real. A autorização de deploy já existe; não confundir pendências de código/configuração/regra com falta de autorização.

Verificação desta rodada: TypeScript `tsc --noEmit` passou; execução conjunta de cinco arquivos Vitest passou com 32 testes; ESLint do simulador terminou sem erros (21 avisos de any em linhas não alteradas); Prettier dos arquivos alterados e `git diff --check` passaram. Os testes HTTP usam fetch simulado, não a clínica de produção.

Esta rodada entrega adaptadores e a correção de semântica de agendamento. Sessão PA, ligação ao portal e cadeia financeira completa continuam pendentes. Não houve commit, push, merge ou deploy desta rodada; o resultado não deve ser apresentado como plataforma concluída.
