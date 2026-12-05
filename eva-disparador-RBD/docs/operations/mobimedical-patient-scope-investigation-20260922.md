# Retomada do fechamento MobiMedical

## Estado verificado

Produção e `origin/main` permanecem em
`87d69a80d13cecb0510cd5dfddb880e5b76a98c9`. O PR #365 está aberto e seu commit
original `129eeaf0ce99269b87ec6c07dc5bfd93936f6ad5` acrescenta troca de conta;
isso, isoladamente, não corrige o PA. O deploy GitHub 35689819833 foi bem-sucedido
para a versão de main; não publicou as alterações desta retomada.

O worktree temporário anterior não estava presente ao retomar. A branch e o
histórico de alterações foram preservados; as mudanças não commitadas estão
sendo recuperadas em worktree persistente e serão novamente testadas. Não se
deve reutilizar um recibo antigo para certificar o candidato recuperado.

## Defeito do PA reproduzido anteriormente

O navegador autenticado recebeu um único contexto clínico MobiMedical do servidor,
mas a seleção administrativa persistida no navegador fez o cliente consultar
readiness para outra empresa. Chamando as RPCs com o contexto clínico correto,
o servidor retornava `READY_TO_REQUEST`, `authLinked=true`, `canRequest=true`,
titular e três dependentes. Tokens e identificadores pessoais não são registrados
neste documento.

## Correção restaurada e verificada

`resolveClientScope` prioriza um único contexto clínico autorizado pelo servidor.
Quando existem múltiplos contextos, exige seleção inequívoca; não usa fallback
administrativo para uma ambiguidade clínica. As autorizações clínicas, RLS e
elegibilidade continuam sendo conferidas no servidor.

A primeira restauração passou nos 22 testes de `clinic-request-feedback`, no
typecheck e no guard de formatação. O commit local `66e1b9fa` preserva essa
correção. Alterações posteriores devem produzir novos recibos.

Depois da integração das lanes, passaram 47 testes em 10 arquivos: portal,
primeiro acesso, recuperação (incluindo handler executável), logout, autorização
de checkout, recibo financeiro e manifesto. O inventário validou 102 funções.
Esses resultados não substituem a execução SQL/pgTAP: o Docker local estava
desligado e não foi reiniciado para evitar acionar containers compartilhados.

A revisão corrigiu a assinatura da RPC de recovery e seu estado atômico,
impediu que senhas fossem passadas ao banco e revalidou telefone verificado,
empresa e dispositivo nas etapas de envio. Conta legada sem telefone confirmado
não recebe recuperação automática por um número apenas declarado no profile.

## Publicação ainda não comprovada

### Integração posterior ao candidato `6f0469f6`

- O CI `eva-v11-db-local` 35733130798 aprovou o histórico de migrations,
  pgTAP e verificações fake de concorrência/PostgREST naquele SHA.
- O Quality 35733130618 falhou no secret scan: uma senha propositalmente
  inválida, derivada de CPF sequencial fictício em teste negativo, foi
  classificada como `generic-api-key`. A ocorrência histórica recebeu somente
  uma exceção de fingerprint exato, com hashes imutáveis de arquivo e linha
  validados pelo reconciliador. Nenhuma credencial real foi identificada nessa
  ocorrência; a regra permanece ativa. O teste atual deriva o alias formatado.
- A entrada clínica agora passa o handoff validado por props em memória ao
  formulário OTP/senha. Não exige e-mail ou consulta prévia, não coloca o
  handoff em URL/storage e só anuncia sucesso após `completed === true`.
- Foram integrados os testes financeiros da frente Terra e testes pgTAP
  específicos de recovery, incluindo expiração, limite de tentativas,
  replay e usuário divergente. Os novos casos SQL ainda precisam de execução
  no CI; o recibo anterior não os cobre.
- O manifesto de release agora lista explicitamente os três prefixos de
  migrations, conferidos por teste contra o pacote backend.

As alterações posteriores exigem novo CI no SHA final; não foram publicadas.

O candidato precisa integrar acesso/recuperação, checkout e migrations; validar
histórico de banco e testes negativos; publicar o SHA final; conferir versão
servida e jornada autenticada. Nenhum envio, cobrança ou consulta real decorre
automaticamente destes testes.

O responsável confirmou o Chip02, `(41) 99726-4473`, como canal receptivo oficial.
O portal candidato oferece um link WhatsApp para iniciar o cadastro nesse canal;
o lookup neutro não cria uma conta ou envio. A consulta de configuração confirmou
que esse é o único vínculo receptivo ativo; os demais dispositivos conectados
estão em `draining`. A correção de recuperação deve selecionar a rota receptiva
ativa única por empresa e revalidá-la antes de emitir ou registrar envio.
Ambiguidade, agente inativo ou mudança de rota continuam bloqueando o envio.

O CI completo de `40f6c0d3` passou (Quality 35744820879 e banco 35744820948).
Esse recibo não cobre o link público e a nova seleção de rota, posteriores ao SHA.
Consulta somente leitura confirmou que a função remota de primeiro acesso já
exige agente receptivo, sem exigir igualdade com o agente da integração clínica.
Não é necessário alterar o agente clínico ou suas credenciais para o cadastro.
O callback de consulta agendada não comprova término de PA: falta sua correlação
autenticada específica, e abrir um link não conta como consulta concluída.
O canário depende de participante consentido, oferta/valor e atendimento
definidos antes de acionar efeitos externos.
