# MobiMedical — avanço do runtime e impedimentos de produção

## Estado e autoridade

`LOCAL_RUNTIME_PARTIAL_NOT_DEPLOYED`.

Usuário autorizou concluir a implementação e publicar. Essa autorização não fornece identidades de teste, segredo da conta Asaas ou correspondência entre planos comerciais e planos LSX. Campanhas permanecem pausadas. Nenhuma aprovação genérica de deploy precisa ser solicitada novamente.

Candidato base: `01ae3a139267583c946f3f483a9ac404a81bf50c`. Cápsula runtime v2: `701a9ec6f538bff6e4652a3609a77510905c71c5910450bd5b9102f4c3bb2d39` (JSON canônico ordenado, sem o campo de hash). Supabase e Yatta Lab orientaram autorização, separação de ambientes, migrations forward e revisão de prontidão; não há liberação automática por testes locais.

## Alterações desta rodada

- Dois agentes Terra em medium: endpoint de sessão PA e ingresso Asaas. Luna em low: processo de publicação/inventário. Root: contratos, SQL, revisão de autorização, testes PostgreSQL e empacotamento.
- Nova migration `20260905194753_eva_clinic_emergency_sessions.sql`, criada pelo CLI: sessões privadas, exclusão de tentativa concorrente por beneficiário/produto, uma tentativa gratuita persistente, estados ACTIVE/UNKNOWN e reserva de quota paga condicionada a correlação canônica de recebimento.
- Endpoint `eva-clinic-emergency-session`: usuário autenticado, escopo exato, agente da empresa, retorno HTTPS configurado no servidor, gates de efeito, claim durável e resultado inconclusivo sem repetição cega.
- CPF removido do corpo aceito por `eva-clinic-appointment`. Nova RPC service-only resolve o documento do beneficiário pelo vínculo Auth/CLIENT e binding verificado. Falta de identidade retorna erro recuperável antes do claim/provider.
- Binding exige `metadata.identityHashScheme = sha256-cpf-digits-v1` e referência SHA-256 dos dígitos igual ao documento canônico. Não houve preenchimento/backfill ou verificação de pessoas reais. Dependente sem identidade própria vinculada não herda documento do titular.
- Revisão corrigiu uso de helper de capacidade que teria bypass por service JWT: a nova autorização usa o overload vinculado explicitamente ao actor, além do relacionamento do cliente. Auditoria usa reason codes canônicos existentes.
- `asaas-webhook`: token do header resolvido por configuração secreta de conta/empresa/ambiente, antes da leitura do body. Reusa inbox durável. Retorna PENDING_PROCESSING, nunca pagamento aplicado ou benefício concedido.
- Config/inventário/manifesto atualizados: 80 Functions no inventário global; pacote com 32 Functions e 117 migrations. Preflight passou. Nenhuma dessas publicações foi executada nesta rodada.

## Evidência remota somente leitura

- GitHub main: `6c715213faa63392cfcd6cf24aa73624351c7074`; nenhuma PR encontrada para a branch candidata atual.
- Projeto Supabase `cuzhggjtfamlhdvbzafj`: última migration registrada `20260902044429`; zero configurações clínicas, zero bindings ativos e zero benefícios.
- Produto MOBIMEDICAL ativo, `sales_enabled=true`, `billing_enabled=false`, metadata sem parâmetros de plano. Consulta por ofertas financeiras com product_key contendo mobi retornou nenhuma oferta.
- Não interpretar esse inventário como inexistência de dados em outras autoridades: a correspondência comercial ainda precisa ser confirmada antes de publicação/ativação.

## Testes

- Fixture PostgreSQL 15 isolada, sem rede/portas/bind mounts: corrida de dois claims, reuso ACTIVE, idempotência da conclusão, URL estrangeira negada, gratuidade não restaurada, CONFIRMED sem liberação, RECEIVED com quota, reversão bloqueando acesso, UNKNOWN sem retry, autorização do actor e troca de documento invalidando binding.
- A fixture é mínima: não certifica schema completo, todas as policies existentes ou integração LSX real.
- Suíte final integrada após remoção do CPF do caller: 273 arquivos / 1.326 testes aprovados. TypeScript, ESLint das novas suítes/script e diff check aprovados.
- Contêiner temporário encerrado após os testes; somente fixtures sintéticas descartadas. Nenhum banco existente foi utilizado ou alterado.

## O que impede declarar o produto completo

1. Falta provisionamento canônico EVA → LSX e ativação de bindings; não foi criado paciente real.
2. Faltam planos pagos aprovados no registro financeiro e correspondência LSX, inclusive o plano usado no teste grátis. Pergunta enviada ao usuário: confirmar ofertas e limites, sem presumir PA ilimitado.
3. Falta processador transacional Asaas → ledger V11 → benefício. A tabela privada de correlação recebimento/benefício existe como fronteira de validação; ninguém a preenche automaticamente ainda. Não converter inbox em recibo fictício.
4. Falta integração de sessão PA à tela e reconciliação de encerramento por prova do fornecedor. Nenhum parâmetro de retorno pode marcar consulta como concluída. Até existir reconciliação, uma sessão ACTIVE/UNKNOWN não libera outro claim.
5. Falta configurar segredos server-side e origem de retorno. Nunca incluir valores reais em arquivo/versionamento: `EVA_ASAAS_WEBHOOK_CONNECTIONS`, `EVA_ASAAS_ENVIRONMENT`, `EVA_CLINIC_EMERGENCY_RETURN_URL` e, quando utilizado, `EVA_PUBLIC_ORIGIN`.
6. Falta identidade de paciente autorizada para o canário; pergunta enviada ao usuário.
7. Faltam certificação integrada no SHA final, reconciliação remota de migrations/Functions, deploy forward e provas `/readyz`/rotas autenticadas. Não houve commit, push ou deploy nesta rodada.

## Próxima execução

Preservar este diff; não reiniciar descoberta global. Usar os contratos e testes acima para conectar provisionamento, UI/retorno e ledger, com o mapeamento comercial confirmado. Validar o schema completo e a compatibilidade do candidato antes de publicar. A autorização de produção já existe, mas o resultado continua parcial e os gates técnicos não devem ser removidos para antecipar a data de entrega.
