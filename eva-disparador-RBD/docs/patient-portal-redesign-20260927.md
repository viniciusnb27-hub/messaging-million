# Portal MobiMedical — experiência do paciente

## Escopo

Interface exclusiva de /cliente/saude: P.A. em primeiro plano, agendamento separado, família/financeiro para titular e perfil/preferências. Não altera benefícios, faturamento, cadastro clínico, histórico de consultas, campanhas, migrations ou Edge Functions.

Revisão de identidade e Perfil: uso dos logos existentes do site MobiMedical, paleta turquesa/azul-marinho e slogan “Saúde Digital, Cuidado Real”. Controles maiores para leitura/toque. O Perfil permite alteração da própria senha e de um e-mail opcional de contato através do Supabase Auth já existente.

## Mudanças

- Navegação única responsiva: topo no computador, rodapé fixo com safe-area no celular.
- Tema claro inicial independente do tema administrativo; preferência em mobimedical-patient-theme.
- Hierarquia e cores exclusivas MobiMedical; retorno ao P.A. disponível em todas as seções.
- Esconde snapshots antigos se atualização falhar; não confunde erro com ausência de benefícios/pagamentos.
- Retorno CANCELED/CANCELLED/COMPLETED é somente orientação; nunca prova de consulta médica.
- Retorno legado do CRM vai apenas para o host canônico do paciente, copiando código/status validados. Nenhum token/sessão é transferido; pode exigir login no host do paciente.
- Proteção de resposta tardia ao trocar beneficiário, sair da conta ou desmontar a tela.

## Base

Frontend conferido idêntico entre a base local 59499d0eaac9b8ecfa75975d8bf54fd77c0a6cd1 e main remoto 038c37d4331286a6b939eb21151e8675d2c89453. O único commit intermediário contém o reparo de retorno clínico (backend/workflow), preservado na publicação do PR.

## Prévia local segura

Executar vite --config vite.patient-preview.config.ts com dependências do projeto. URL http://127.0.0.1:4187. Usa o componente real e os hooks reais de leitura com conector simulado, identidade fictícia e sem tráfego para Supabase, Asaas ou LSX. Não é uma sessão clínica nem produção.

O helper de configurações da conta também recebe alias específico na prévia: suas gravações são bloqueadas com mensagem explícita. Nunca usar a prévia como prova de alteração real de credenciais ou gravar nela uma senha real.

## Limites das configurações da conta

- Senha nova e confirmação; mínimo de 12 caracteres e política adicional mantida no servidor.
- Alterações são vinculadas à sessão/identidade capturada. Não aceitam escolher outro paciente/beneficiário como alvo.
- `user_metadata.patient_contact_email` é um contato opcional, não verificado. Não muda `Auth.email`, CPF, telefone, vínculo clínico, permissões ou recuperação por WhatsApp.
- A gravação deste contato não habilita disparo de e-mail nem sincronização com CRM/LSX. Tais usos futuros exigem fluxo próprio de verificação e integração.
- Contato é consultado novamente ao abrir Perfil. Senhas não são escritas em metadata, logs ou armazenamento da interface.
- Casos de sessão expirada, identidade divergente e falha do servidor não apresentam sucesso.
- Referências: [Supabase updateUser](https://supabase.com/docs/reference/javascript/auth-updateuser) e [autenticação por senha](https://supabase.com/docs/guides/auth/passwords). Não usa `current_password`, ausente na versão instalada.

## Verificação

- 37 arquivos / 268 testes de portal, fronteira de host, saída da conta, callbacks, tema e configurações da conta passaram na revisão de 27/09/2026.
- Revisão independente dos limites de identidade, preservação de Auth.email e respostas tardias, sem pendências acionáveis.
- TypeScript e build cliente/servidor.
- Inspeção visual via navegador: desktop, larguras efetivas de celular 320px e 389px (sem overflow), temas claro e escuro, logos e abas. Gravações da prévia retornam bloqueio explícito, não sucesso simulado.
- O runner documental superior foi tentado: a etapa de pnpm install recusou substituir o node_modules compartilhado do worktree, corretamente preservando dependências. Checks focados foram executados diretamente com as ferramentas instaladas.

## Publicação e limites

Exige CI do PR e deploy da aplicação por SHA imutável. Não exige deploy Edge ou migrations.
Não considerar esta interface prova de recuperação do erro CSRF observado no atendimento do fornecedor. A sessão clínica preexistente e seu resultado não foram apagados nem modificados; consulta concluída exige evidência autenticada do médico. Campanhas e cobranças não foram acionadas.
