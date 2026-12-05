# Redesign do portal do paciente MobiMedical

| Arquivo                                 | Conteúdo                                                                                                                  |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `AUDITORIA.md`                          | Problemas de UX encontrados antes do redesign                                                                             |
| `DESIGN.md`                             | Tokens, tipografia, componentes e regras                                                                                  |
| `mockups/portal-mockup.html` (+ `.png`) | Mockup de alta fidelidade, autocontido                                                                                    |
| `antes/`, `depois/`                     | (base 19/10, não incluídas nesta branch) 24 telas × 390×844 (`-mobile`) e 1440×900 (`-desktop`)                           |
| `comparativo/`                          | (base 19/10) Antes × depois lado a lado, por tela e tamanho                                                               |
| `comparativo/pa-compacto/`              | (base 19/10) Início: versão anterior × cartão de PA compacto com consentimento por ação                                   |
| `refs/`                                 | Referências enviadas pelo dono                                                                                            |
| `2610/`                                 | **Atual.** Reaplicação sobre o upstream de 26/10: `NOTAS.md`, `antes/`, `depois/`, `comparativo/` (32 telas × 2 tamanhos) |

## Ver localmente (sem servidor, sem dados reais)

```sh
pnpm install
pnpm exec vite --config vite.patient-preview.config.ts   # http://127.0.0.1:4188
```

- `/login?s=anon` (início do acesso), `/login?s=locked` (CPF + PIN), `/login?s=pinless` (criar PIN)
- `/cliente/saude?s=paid | trial | none | overdue | account-only | error | loading | dependent | proposal`
- `/cliente/saude?s=privacy | terms` (aceites), `/privacidade`, `/termos`, `/cliente/empresa?s=paid`
- `/primeiro-acesso?challenge=00000000-0000-4000-8000-000000000000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA`
- `/login?s=phone`, `/cliente/saude?s=remembered | pix`, `/planos` (`?planos=erro`): telas novas de 26/10
- `/` mantém a prévia antiga (modo legado, conector Supabase simulado)

O cenário fica salvo na aba (sessionStorage) até outro `?s=`. As respostas do BFF vêm de
`tests/fixtures/patient-portal/native-fetch.ts`; nenhuma chamada sai da máquina e nada é gravado.
