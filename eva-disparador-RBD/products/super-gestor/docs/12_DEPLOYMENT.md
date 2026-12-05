# Implantação

## Ambientes

- local;
- preview;
- homologação;
- produção.

Cada ambiente possui:

- Supabase separado;
- credenciais separadas;
- buckets separados;
- providers em modo correspondente;
- domínios separados.

## Ordem

1. Criar Supabase.
2. Aplicar migrations.
3. Gerar tipos.
4. Configurar storage.
5. Criar usuários administrativos.
6. Configurar secrets.
7. Deploy Edge Functions.
8. Deploy web.
9. Testes smoke.
10. Ativar fake.
11. Homologar providers.
12. Ativar sandbox.
13. Canário de produção.
14. Liberação gradual.

## Rollback

Código volta para a versão anterior. Migrations destrutivas são proibidas. Mudanças de schema usam expand/contract.
