# Portal do paciente: publicação e correção da origem clínica

## Referência verificada

Deploy `35766083599` concluído com sucesso no SHA
`721af21f10f2e1d1b1c6416ab69e810ebf507980` em 2026-09-22.
`paciente.yattatecnologia.com/releasez` e `crm.yattatecnologia.com/readyz`
responderam HTTP 200 com esse SHA; config e Supabase estavam saudáveis.
O health interno não é publicado em `/readyz` no host do paciente.

Quatro migrations de fechamento foram confirmadas no ledger. As seis funções
do manifesto comercial estavam ACTIVE. As sete RPCs de recuperação negavam
EXECUTE a PUBLIC/anon/authenticated e permitiam apenas service_role. A nova
tabela privada de desafios possui RLS e ACL somente do proprietário; o advisor
informativo de ausência de policy é esperado, sem acesso direto de pacientes
ou service_role. Nenhum novo aviso de search_path ou definer autenticado.

Na mesma sessão autenticada do navegador, após reload, apareceram PA habilitado,
um benefício, titular com três dependentes, pagamentos e troca de acesso.
Não foi iniciado atendimento, enviada mensagem nem gerada cobrança.

## Falha comprovada e escopo complementar

A agenda exibiu erro de carregamento. Preflight OPTIONS com Origin exatamente
`https://paciente.yattatecnologia.com` retornou HTTP 403, sem Allow-Origin, em
`eva-clinic-catalog`, `eva-clinic-emergency-session` e `eva-clinic-appointment`.
A fonte publicada e a fonte no SHA acima adicionavam apenas CRM à configuração
de origens. A visibilidade do botão PA não comprovava funcionamento da chamada.

Correção: incluir o host HTTPS exato do paciente como origem própria, preservar
CRM e origens explicitamente configuradas, manter rejeição de origens falsas,
subdomínios e hosts semelhantes. Não alterar JWT, autenticação, escopo de empresa,
beneficiário, elegibilidade, credenciais ou gates de efeitos externos.

O manifesto complementar limita a publicação às três funções clínicas. Exige
certificação do SHA final; não reaplica migrations nem ativa providers. Validar
OPTIONS permitido/negado e agenda pela sessão real após a publicação. A chamada
de PA e o encerramento clínico continuam dependentes de teste real consentido.

## Pendências comerciais separadas

Comprovar OTP e mensagens entregues, recuperação concluída, compra e conciliação,
encaminhamento e conclusão clínica autenticada com participante, oferta e valor
previamente definidos. PA ACTIVE ou URL aberta não provam consulta concluída.
Não iniciar lote comercial nem declarar a jornada completa a partir deste deploy.
