# Supabase: ligar a proteção de senha vazada e o track_functions (passo a passo do dono)

Projeto de produção: `cuzhggjtfamlhdvbzafj`. Nenhum dos dois passos exige migration, deploy ou
parada do sistema. Quem estiver logado continua logado. Faça primeiro em homologação
(`tvgxoxlpdpwxbndlncdy`) se quiser ver o efeito antes.

## 1. Proteção contra senha vazada (equipe)

**Para que serve:** impede que alguém da equipe cadastre uma senha que já apareceu em lista de
vazamento (por exemplo "123456"). Paciente entra por celular e PIN; isto vale para a equipe.

1. Abra o painel do Supabase e escolha o projeto da Eva.
2. Menu **Authentication** → **Sign In / Providers** → seção **Password security** (em alguns
   painéis fica em **Authentication** → **Policies**).
3. Ligue **Prevent use of leaked passwords**.
4. Se quiser, suba o tamanho mínimo da senha para 10 ou mais e marque as exigências de letra e número.
5. Clique em **Save changes**.

**Atenção:** o recurso pode exigir o plano **Pro** (ou superior). Se o botão aparecer travado,
é o plano.

**Como conferir:** em **Advisors** → **Security Advisor**, o alerta `auth_leaked_password_protection`
some. Teste criando um usuário de teste com a senha `123456`: deve ser recusada.

**Como desfazer:** desligue a mesma chave. Senhas já criadas não mudam.

## 2. track_functions (contagem de uso de cada função do banco)

**Para que serve:** hoje o banco não conta quantas vezes cada função é chamada
(`pg_stat_user_functions` está vazia). Sem isso não há prova de que uma função está morta, então
nenhuma é apagada. Ligando, depois de 90 dias a limpeza do banco passa a ter base.

**Custo:** pequeno. O banco passa a anotar uma contagem por chamada de função.

Faça de um destes dois jeitos (o primeiro é o preferido):

1. **Painel:** **Database** → **Settings** (ou **Database** → **Extensions/Configuration**, conforme
   a versão do painel) → procure o parâmetro `track_functions` → valor `pl` (conta só as funções
   em PL/pgSQL, que são as da Eva) → salvar.
2. **SQL Editor** do painel, colando e executando:

   ```sql
   alter database postgres set track_functions = 'pl';
   ```

   Se o Supabase recusar por falta de permissão (só superusuário altera esse parâmetro), abra um
   chamado no suporte do Supabase pedindo: "set track_functions = 'pl' no projeto
   cuzhggjtfamlhdvbzafj". A Eva não consegue fazer isto por migration (uma migration que falha
   trava o deploy inteiro), por isso fica com o dono.

**Como conferir** (depois de algumas horas de uso), no SQL Editor:

```sql
show track_functions;
select count(*) from pg_stat_user_functions;
```

O primeiro deve mostrar `pl`; o segundo, um número maior que zero.

**Como desfazer:**

```sql
alter database postgres reset track_functions;
```

## Depois de ligar

Avise o time para registrar a data em `docs/ESTADO-ATUAL.md`. A revisão de funções sem uso só vale
com 90 dias de contagem, a partir da data em que ligou.
