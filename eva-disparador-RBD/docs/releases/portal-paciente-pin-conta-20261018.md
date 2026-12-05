# Portal do paciente: CPF + PIN em qualquer aparelho

Release `patient_account_pin_20261018` · migration `20261018010000_eva_patient_account_pin_login.sql` · Edge Function `eva-patient-auth-notify`

## Como fica o acesso

| Situação                            | O que o paciente faz                                                                                                |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| Já é cliente e tem PIN              | Digita **CPF + PIN** e entra, em qualquer celular ou computador, a qualquer hora.                                   |
| Prefere não usar o PIN, ou esqueceu | **Entrar com código do WhatsApp**: CPF → código no WhatsApp cadastrado → entra.                                     |
| Esqueceu o PIN                      | **Esqueci meu PIN**: CPF → código no WhatsApp cadastrado → cria um PIN novo. Os outros aparelhos são desconectados. |
| Primeiro acesso                     | Igual a hoje: CPF → código no WhatsApp → cria o PIN.                                                                |

Depois de 15 minutos o portal se bloqueia, como hoje. Para voltar, o paciente digita CPF + PIN de novo.

Quem já criou o PIN antes desta versão (PIN "do aparelho") continua entrando naquele mesmo navegador com o PIN antigo. Nesse primeiro uso o PIN passa a valer para a conta toda, a não ser que seja um PIN fácil (1234, 1111...). Nesse caso o paciente precisa criar outro pelo "Esqueci meu PIN" para usar em outros aparelhos.

## O que muda em risco (para decisão do dono)

Até agora o PIN só funcionava no navegador onde o paciente tinha confirmado o código do WhatsApp. Para invadir uma conta, alguém precisava estar com o WhatsApp do paciente ou com o próprio aparelho dele.

Com esta mudança, **o PIN vira uma senha de verdade**: basta saber o CPF e o PIN, de qualquer lugar. É mais cômodo, mas o PIN tem só 4 números (10.000 combinações), e o CPF não é segredo.

Proteções colocadas para compensar:

1. **Pausa por CPF:** 5 PINs errados em 15 minutos pausam o acesso por PIN daquele CPF por cerca de 15 minutos. Com 10 erros em 24 horas, a pausa só termina quando o paciente confirma um código pelo WhatsApp. Com isso, quem tenta adivinhar consegue no máximo 10 tentativas por dia, ou seja, cerca de 0,1% de chance por dia, e depois fica travado até o dono da conta usar o WhatsApp.
2. **Pausa por rede (IP):** mais de 30 erros por hora vindos da mesma rede bloqueiam aquela rede. Isso dificulta quem testa um PIN comum em muitos CPFs diferentes.
3. **Sem descobrir quem é cliente:** CPF que não existe, CPF sem PIN e PIN errado recebem exatamente a mesma resposta, contam igual para a pausa e demoram o mesmo tempo para responder. A tela não revela se um CPF é paciente.
4. **PIN guardado com segurança:** o banco não guarda o PIN. Guarda só uma "impressão" do PIN feita com uma chave que fica fora do banco e depois embaralhada com bcrypt, um método feito para ser lento. Quem copiar só o banco não consegue descobrir nenhum PIN.
5. **PINs fáceis bloqueados:** números repetidos (1111), sequências (1234, 4321), pares (1212, 1122), espelhados (1221), anos de 1950 a 2039 e padrões do teclado (2580...).
6. **Trocar o PIN exige o WhatsApp:** criar ou trocar o PIN só é possível depois de confirmar um código no WhatsApp naquele mesmo aparelho, nos últimos 10 minutos. Quem entrou só com o PIN não consegue trocá-lo.
7. **Avisos no WhatsApp:** o paciente recebe uma mensagem quando a conta é acessada com CPF + PIN em um aparelho novo e quando o PIN é trocado. A mensagem não contém PIN, código, CPF nem link.
8. **Registro (auditoria):** toda tentativa, certa ou errada, fica registrada com data e com versões cifradas do CPF, da rede e do navegador. Logins, criações e trocas de PIN também ficam no registro de comandos da Eva.

### Risco que continua existindo

- Alguém que **saiba** o PIN (porque viu o paciente digitando, ou porque o paciente usa o mesmo PIN do cartão ou do celular) entra na conta de qualquer lugar. O aviso no WhatsApp é o que permite ao paciente perceber e trocar o PIN.
- A pausa por CPF também pode ser usada para **incomodar**: alguém que erre o PIN de propósito pausa o acesso por PIN daquele paciente. A conta não é invadida, e o paciente continua entrando pelo código do WhatsApp.

## Padrões recomendados (já aplicados)

- PIN de 4 números, como o dono pediu. Se no futuro o portal tiver dados mais sensíveis, o mais simples é passar para 6 números.
- Pausa de 15 minutos depois de 5 erros. Depois de 10 erros em 24 horas, a pausa só termina com o código do WhatsApp.
- Bloqueio da tela depois de 15 minutos (igual a hoje).
- Avisos no WhatsApp ligados (no máximo 1 de cada tipo a cada 10 minutos por paciente).

## Configuração recomendada antes de ativar

- **`EVA_PATIENT_AUTH_TRUSTED_IP_HEADER`** (por exemplo `x-real-ip`, se o proxy da VPS sempre sobrescreve esse cabeçalho). Sem ela, o servidor não sabe o IP de cada paciente. Todos passam a dividir uma única cota de rede, que é mais folgada (300 erros por hora), e a proteção por rede fica fraca. A pausa por CPF continua valendo de qualquer forma.
- Não é preciso nenhuma chave nova. O acesso por PIN usa as chaves que o portal já tem.

## Detalhes técnicos (para a equipe)

- O BFF (`src/lib/patient-auth-server.ts`) recebe CPF + PIN em `/api/patient-auth/pin/login` (o `/unlock` antigo vira um apelido dessa rota). O PIN nunca sai do servidor. O banco recebe `HMAC(pepper, pin)` e compara com `crypt()` (bcrypt, custo 10).
- Num navegador novo, o BFF abre uma sessão nativa do Supabase Auth com uma senha interna da conta. Essa senha é derivada do pepper e de uma versão, nunca é guardada e é trocada a cada criação ou troca de PIN; essa troca encerra as outras sessões. O navegador ganha a própria linha em `eva_patient_auth_devices`, como no login por código. O gate `eva_patient_auth_session_allowed` não mudou: sem o cookie e a prova do BFF, a sessão não serve para nada.
- Novas ações em `eva_patient_auth_command`: `pin_login`, `pin_login_complete`, `pin_login_abort`, `account_pin_prepare`, `account_pin_set`, `notice_claim` e `notice_finish`. As ações antigas (`pin`, `unlock`) continuam iguais para o app anterior durante a troca de versão.
- Ordem de deploy: migration, depois a Edge Function, depois o app (execução B da release).
