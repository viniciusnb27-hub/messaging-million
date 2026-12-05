# Volume 20x num Postgres descartável (VPS)

O volume 20x não cabe no disco da homologação. Estes scripts sobem um Postgres 17 (imagem do
Supabase) **com os dados em memória** (`--tmpfs`, 24 GB; nada no disco da VPS), aplicam as
migrations do repositório, o seed e a carga, medem antes/depois e são apagados no fim.

Na VPS, com o repositório copiado em `~/carga-20x` (migrations, `scripts/homolog`,
`tests/load/mobimedical/sql` e estes arquivos na raiz de `~/carga-20x`):

1. `df -h /` (deixe pelo menos 60 GB livres) e `free -g` (o container usa até 36 GB de RAM).
2. `sh recriar.sh && sh aplicar.sh` — esperado: 665 de 668 migrations (as 3 do GestorFlow falham
   por causa do `auth.users` mínimo da imagem e não tocam a MobiMedical).
3. Marcador (o Vault da imagem não cifra sem chave): como `supabase_admin`,
   `alter table vault.secrets disable trigger all; insert into vault.secrets (name, description,
secret) values ('eva_environment_marker', 'eva-carga-descartavel:local', 'x'); alter table
vault.secrets enable trigger all;`
4. `sh seed.sh` (seed da homologação, partes 00 a 30) e `sh volume.sh` (1.290.882 titulares,
   1 mês; para sozinho se o tmpfs passar de 21 GB). Pare antes das sessões e rode
   `select carga.sessoes(1, 50000)` (sessões de todos não cabem em 24 GB).
5. `depois.sql` = a migration `20261023200000`; `antes.sql` desfaz. `sh medir.sh` mede os dois.
6. `docker rm -f carga-pg20x`.
