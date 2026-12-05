# Cadastro da Eva na LSX

[← Índice](README.md) · Anterior: [Captação por anúncio, landing page e site](captacao-por-anuncio.md) · Próximo: [Fluxos](fluxos.md)

Decisão do dono em 25/10/2026: **a Eva é a fonte do cadastro.** Nome, e-mail e telefone que o cliente confirma na Eva são os que a LSX (a plataforma de telemedicina) passa a ter. Ninguém edita esses dados na LSX à mão.

**Legenda:** ✅ em produção · 🔨 em construção · ❓ a confirmar.

## 1. O que é espelhado

| Dado                         | Origem na Eva                                                            | Estado                                                  |
| ---------------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------- |
| **Nome**                     | identidade canônica do cliente                                           | ✅ publicado (#782), flag `eva.clinic_lsx_phone_mirror` |
| **E-mail**                   | idem                                                                     | ✅ idem                                                 |
| **Telefone**                 | telefone **confirmado** do usuário do paciente (vínculo principal ativo) | ✅ publicado (#782 e #788)                              |
| CPF                          | é a **chave** na LSX; não muda                                           | ✅                                                      |
| Nascimento, endereço, gênero | a Eva não guarda                                                         | fora do espelho                                         |

Como funciona: um worker do agendador enfileira o cliente quando nome, e-mail ou telefone mudam e atualiza o paciente na LSX. Na ficha 360 do cliente há o cartão **"Reenviar cadastro para a LSX"** (Diretoria, no EVA Flow).

## 2. Regras

- **Telefone só sai se confirmado.** Sem confirmação, nenhum telefone é enviado.
- **CPF é a chave.** Se o paciente da LSX já tem a marca de **outro cliente** da Eva, o worker **recusa** e pede revisão humana (`lsx_patient_marked_other_client`).
- **A mudança vai da Eva para a LSX**, nunca o contrário. Dado diferente na LSX é sobrescrito.
- **O status também vai para a LSX:** SUSPENSO e CANCELADO cortam o acesso; CORTESIA e PAGANTE liberam. Ver [Status do cliente](status-do-cliente.md).
- Tudo é auditado e nada disto cria cobrança.

## 3. Estado em produção (25/10/2026)

- ✅ O espelho de nome, e-mail e telefone e a correção do telefone do paciente estão na main e foram publicados pelos trens próprios. A flag liga por empresa, só com autorização do dono; confira o `/readyz` e a ficha 360 antes de contar com ela.
- ✅ Importação de pacientes da LSX para a Eva (#750), com rotina periódica. Ligar a importação em modo real e a cortesia ainda está em PR aberto (#783 e #804).
- 🔨 **Aplicar o status na LSX automaticamente** a cada mudança.
- ❓ Caso aberto do dono: paciente criado direto na LSX com o mesmo CPF e telefone diferente trava o pronto atendimento até o espelho rodar.

## Para o financeiro e a TI

- A LSX cobra pelas vidas ativas; se o status não chega, a conta da LSX fica errada. Concilie todo mês as vidas da Eva com a fatura da LSX.
- Não crie nem edite paciente direto na LSX: crie pela Eva, para o cadastro nascer com a chave certa.
