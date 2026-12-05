# Contrato da base de leads (`eva_base` no Cofre) — Trem 1

Base de leads no Cofre (`yatta-cofre-postgres-1`, banco `mega_data`, sem porta pública) que vai
receber várias fontes (Receita, iFood, cadastros, listas). As frentes trabalham em paralelo e se
encontram só por estas chaves e nomes.

## Chaves canônicas (todas as frentes)

- `cnpj`: 14 dígitos, só números.
- `email`: `lower(btrim(email))`.
- `telefone`: `55` + DDD + número (celular com 9), só números.
- `canal`: `email` | `whatsapp` | `sms` | `ligacao` | `todos`.
- `fonte`: texto curto (`receita`, `ifood`, `eva_crm`, `site`, ...), sempre com `coletado_em`.

## Regras

- Tudo no schema `eva_base`, aditivo e idempotente (`create ... if not exists`). Tabelas `receita_*`
  nunca são alteradas.
- Cada frente tem seu arquivo SQL e seu job; não editar arquivo de outra frente.
- Nada é aplicado em produção nem colocado no crontab pelas frentes: a coordenação aplica em lote.
- Jobs rodam na VPS, de madrugada, em lotes, com `statement_timeout`; nunca varrem `receita_*` inteira.
- Acesso a dados da EVA (Supabase) pelo job da VPS em modo pull; o Cofre não ganha porta pública.
- Já existe: `eva_base.email_tag` e tabelas de `create-email-tags.sql` (não mexer).

## Frentes

| Frente                             | Arquivos                                                                               | Tabelas `eva_base`                                                     |
| ---------------------------------- | -------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| A: ficha única + usuário read-only | `create-base-schema.sql` (refeito), `create-readonly-role.sql`, `create-base-role.sql` | `empresa`, `empresa_email`, `empresa_telefone`, `fonte_registro`       |
| B: supressão sincronizada          | `create-supressao.sql`, `eva-supressao-sync-job.mjs`                                   | `supressao` (chave + canal + motivo + origem + criado_em)              |
| C: registro de contato             | `create-contato-registro.sql`, `eva-contato-sync-job.mjs`                              | `contato_registro` (chave + canal + campanha + enviado_em + resultado) |

B e C gravam pelas chaves canônicas, sem depender dos ids da frente A; a junção com a ficha é por
`cnpj`, `email` ou `telefone`.
