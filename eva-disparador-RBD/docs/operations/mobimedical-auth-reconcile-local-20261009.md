# MobiMedical — reconciliação Auth ↔ cliente CRM

## Escopo e estado

Implementação local/CI, sobre o main `ae15e87ca26bd4db183c6a260c1974e07e08578e`.
Nenhuma migration remota, deploy, vínculo real de paciente, entitlement,
pagamento ou chamada LSX foi executada.

A primeira consulta bloqueia em `private.eva_patient_plan_scope` quando
o telefone já existe no CRM e a conta ainda não possui vínculo validado.
O bloqueio permanece: telefone sozinho não autoriza associação automática.

## Caminho administrativo

Rota: `/crm/mobimedical-auth-reconcile`, acessível pelo CRM para C-Level.
Selecionar empresa autorizada e CPF exato; consultar prévia mascarada;
selecionar o cliente canônico; confirmar mesma pessoa e justificativa.
O humano autorizado executa a decisão. Este vínculo não concede consulta.

RPCs públicas invoker usam implementações privadas com autenticação,
perfil ativo, membership, capacidade `org.manage`, autoridade C-Level e
configuração MobiMedical ativa. A busca é limitada a 20 candidatos.

O comando `clinic.auth-link.reconcile` usa as autoridades existentes
`eva_client_auth_links`, `eva_commands` e `eva_event_ledger`.
Nenhum CRM, identidade ou ledger financeiro paralelo foi criado.

Proteções: CPF com checksum; telefone Auth confirmado; paciente exclusivamente
client; fingerprint revalidado; bloqueio de titular/produto incompatível,
arquivado, suspenso e divergência financeira/provider; locks transacionais;
idempotência vinculada ao ator e à decisão; sem overwrite de vínculo.
Após falha ambígua, a tela conserva a decisão para retry com a mesma chave.

## Evidência local

- Gate superior obrigatório antes da edição: PASS, 36 componentes.
- Gate de formatação pré-PR: PASS.
- Typecheck: PASS.
- Build cliente/servidor: PASS (warnings preexistentes de bundles/diretivas).
- Vitest focado: 26 testes PASS.
- PostgreSQL isolado: 31 cenários PASS, com predicate paciente e checksum reais.
- pgTAP: 29 assertions PASS sobre a migration real em schema fixture isolado.
- Lint dos arquivos novos: PASS.

Os testes SQL usam capabilities/membership C-Level sintéticos controlados.
Não constituem certificação de RLS no schema completo nem prova clínica/provider.
O CI obrigatório deve aplicar o histórico completo e executar a suíte governada.

## Próximos gates

1. CI completo verde no SHA do candidato e revisão.
2. Aprovação separada para merge/release e migration forward seletiva.
3. Reconciliação Git/remote, preview remoto e publicação do SHA validado.
4. Confirmar a decisão real pelo C-Level; testar a jornada autenticada.
5. Elegibilidade/consulta e efeitos LSX permanecem gates próprios.

## Ampliação autorizada em 09/10 — Financeiro e release restrito

O usuário solicitou a publicação em produção após os gates obrigatórios e uma
aba Financeiro independente no portal do paciente. A instalação do código não
executa a decisão de vínculo do paciente nem uma transação financeira.

A aba usa exclusivamente `eva_client_payment_snapshot`, já existente na EVA:

- visível somente com `canViewPayments`, sem ampliar acesso de dependentes;
- próximo vencimento proveniente da primeira parcela canônica em aberto;
- pagamento por link PIX existente, validado pela allowlist de checkout;
- extrato de recebimentos confirmados, agrupado pelo mês real do pagamento;
- dia e mês em `America/Sao_Paulo`, sem inferir período de cobertura;
- atualização e estados de carregamento, erro, vazio e cobrança indisponível.

Não há nova cobrança, ledger, provider, receipt financeiro ou backend de pagamentos.
Os 65 testes focados do painel e da navegação passaram, assim como o lint do escopo.

O scope `mobimedical_auth_reconcile_20261009` do workflow oficial permite apenas:

1. preview remoto do prefixo `20261009032153`, sem aplicar nem publicar a aplicação;
2. aplicação reconciliada dessa única migration e publicação imutável da aplicação.

Exige main/SHA exatos e certificação terminal bem-sucedida; proíbe Edge Functions,
ativação de provider, segredos, runtime environment e execução de vínculo real.
Contrato focado do release: PASS. O teste local abrangente do reconciliador depende
de ancestralidade Git indisponível no checkout parcial; a prova com histórico completo
deve passar no CI. Não alterar a evidência histórica para contornar esse gate.

Para testar após a publicação: o C-Level humano confirma a associação correta na
tela administrativa; o paciente entra por CPF/PIN, navega no portal e verifica
Financeiro. Abrir o link PIX não confirma pagamento. A confirmação só aparece
depois do receipt canônico da EVA. Consulta e conclusão clínica continuam exigindo
elegibilidade e evidência próprias, sem simulação em produção.
