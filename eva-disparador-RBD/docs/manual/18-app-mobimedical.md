---
titulo: App MobiMedical (celular do paciente)
resumo: O aplicativo do paciente e o servidor que ele usa dentro da EVA: o que existe, como entra, o que está desligado e a ordem para ligar.
icone: stethoscope
---

# App MobiMedical (celular do paciente)

O **App MobiMedical** é a versão para celular do portal do paciente: cadastro, entrar com CPF + PIN, escolher plano, pagar o PIX e abrir o pronto atendimento por vídeo (LSX). Ele **não fala direto com o banco**: fala com um servidor intermediário dentro da EVA, o **BFF patient-mobile**. Posição em 04/11/2026: o código existe nos dois lados, **nada foi publicado** e tudo nasce **desligado**.

> [!ATENCAO]
> **Código pronto não é app no ar.** O servidor (BFF) está na `main` da EVA, mas as migrations dele ainda não foram aplicadas em produção e a chave que o liga está desligada. Não há registro de envio do app às lojas. Nada disso acontece sem o "sim" do dono.

## As duas peças

| Peça                     | Onde mora                                                                                                  | O que faz                                                                                                                          |
| ------------------------ | ---------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| **App** (celular)        | Repositório próprio `mobimedical-app` (Expo / React Native). Pacote `br.com.mobimedical.app`, versão 1.0.0 | Telas de cadastro, entrar, planos, PIX, pronto atendimento, histórico, especialista                                                |
| **BFF `patient-mobile`** | Repositório da EVA: `src/lib/patient-mobile-server.ts`, rota `/api/patient-mobile` no mesmo site do portal | Troca CPF + PIN/código por **tokens do app**, guarda a sessão de verdade no servidor e repassa só as chamadas permitidas ao portal |

```mermaid
flowchart TD
  P([Paciente]) --> A[App MobiMedical]
  A -- "/api/patient-mobile" --> B[BFF patient-mobile na EVA]
  B --> S[(Sessões do app no banco, schema private)]
  B --> R[Mesmas RPCs e funções do portal web]
  R --> L[LSX: pronto atendimento]
  R --> AS[Asaas: PIX]
```

- O **contrato** entre as duas peças está congelado na versão 1 de 03/11/2026 em `docs/contrato-mobile.md` (a cópia no app pode ficar para trás: quem muda um lado avisa o outro).
- O endereço do servidor para o paciente é `https://app.mobimedical.com.br/api/patient-mobile`. A homologação é `paciente-homolog.yattatecnologia.com`.

## Como a segurança funciona (em linguagem simples)

- O app guarda **só dois tokens sem significado** no cofre do celular. O login real do Supabase e o PIN **nunca saem do servidor**.
- O token de uso vale **15 minutos**. O de renovação vale 30 dias para quem entrou e é trocado a cada uso. Se o mesmo token de renovação aparecer duas vezes, a sessão inteira é derrubada (sinal de cópia roubada).
- Cada token só vale no **aparelho** que o recebeu.
- Login: CPF + PIN de 4 dígitos, ou código de 6 dígitos por WhatsApp. PIN errado várias vezes pausa a conta (`pin_locked`) e o paciente volta ao código do WhatsApp.
- Existe **limite de tentativas** por CPF, por aparelho e por IP.
- Sessão parada por 15 minutos fica **travada**: o app pede o PIN de novo sem perder a conta (`423 session_locked`).
- Cadastro novo: a conta é criada **antes** do código (`pending_verification`) e o código do WhatsApp confirma o celular logo depois (decisão do dono, 03/11/2026). Conta que não confirma em 7 dias é limpa.
- O servidor só repassa ao portal as operações da lista permitida (`/proxy`). Fora da lista: `403 operation_denied`.
- O app só abre endereços de uma lista (LSX para o vídeo, Asaas para o pagamento).

## Chaves e travas

| Trava                             | Onde é ligada                                                             | O que segura                                                                  | Estado    |
| --------------------------------- | ------------------------------------------------------------------------- | ----------------------------------------------------------------------------- | --------- |
| `EVA_PATIENT_MOBILE_AUTH_ENABLED` | Variável do servidor do site (`runtime.env` na VPS), não é chave do banco | O servidor inteiro. Desligado, `/session` diz "não liberado" e o resto dá 404 | ligada    |
| `EVA_PATIENT_MOBILE_MIN_VERSION`  | Idem                                                                      | Versão mínima do app (abaixo dela: `426`, "atualize o app"). Padrão `1.0.0`   | `1.0.0`   |
| `eva.patient_erasure_auto`        | Chave do banco, por empresa (`eva_admin_set_feature_flag`)                | Conclusão automática da exclusão de conta e cobrança de dívida pelo WhatsApp  | desligada |
| `eva.patient_push_send`           | Chave do banco, por empresa                                               | Envio de notificações (o app já registra o aparelho, mas nada é enviado)      | desligada |

Como ligar o servidor: **não é** pela tela de chaves. O workflow de produção tem um escopo próprio (`edge_manifest=patient_mobile_auth_enable`) que grava `EVA_PATIENT_MOBILE_AUTH_ENABLED=true` no `runtime.env` e depois pede uma recarga do site com o mesmo SHA (`runtime_recreate`). Está descrito em [Release por trens](release-por-trens.md).

## Exclusão de conta e retenção

- O paciente pede a exclusão dentro do app (e pela página pública `/excluir-conta`). Regra do dono: **o pedido nunca é recusado por dívida**.
- Com `eva.patient_erasure_auto` **desligada** (hoje), o pedido só é **registrado**: nada é apagado, cobrado ou enviado, e a equipe trata o caso.
- Com a chave ligada: sem dívida, a conta é excluída. Com dívida, o app mostra o valor (já com a multa prevista) e a cobrança vai para a fila do WhatsApp. Quando a dívida é paga, repetir o pedido conclui.
- O **prontuário clínico fica retido por 20 anos** (Lei 13.787); só o acesso do paciente é encerrado.
- Ao concluir uma exclusão, hoje o passo final é **manual**: revogar o usuário (`revoke_user`) e apagar o push da conta (ESTADO-ATUAL, 03/11).

> [!PENDENTE]
> **Cobrar dívida pelo WhatsApp dentro do fluxo de exclusão** é decisão de negócio e de LGPD. Antes de ligar `eva.patient_erasure_auto`: revisão jurídica e revisão humana (área sensível: portal do paciente e dinheiro).

## O que falta antes de publicar

> [!PENDENTE]
> **O servidor do app (`EVA_PATIENT_MOBILE_AUTH_ENABLED`) está ligado em produção desde o Release 1 (03/11).** Falta conferir: (1) o dono decidir se o final do telefone (`phoneTail`) pode aparecer na tela de entrada, porque ele revela que o CPF tem conta (o portal web já faz igual); (2) ajustar o texto de `/excluir-conta`, que diz que o acesso termina no pedido, mas hoje a sessão continua aberta; (3) teste em aparelho real, para confirmar que o app não manda os cabeçalhos `Origin` e `Sec-Fetch-*`.

> [!PENDENTE]
> **Lojas (Apple e Google):** ícones definitivos, contas de publicação, textos e capturas de tela (o roteiro está em `docs/loja` do repositório do app) e o identificador do projeto de atualizações pelo ar (EAS). Enviar às lojas é decisão do dono.

> [!PENDENTE]
> **Notificações (push):** o aparelho já é registrado, mas só vale ligar `eva.patient_push_send` quando o app desvincular o aparelho ao sair da conta. Sem isso, a notificação iria para quem já saiu.

## Ordem sugerida para o que falta

1. Conferir os arquivos de verificação dos links do app (`/.well-known/apple-app-site-association` e `/.well-known/assetlinks.json`), que o site serve a partir de variáveis do servidor.
2. Publicar o app nas lojas (versão mínima `1.0.0`).
3. Só depois, push e exclusão automática, cada uma com decisão separada do dono.

## Se algo der errado

- **Desligar na hora:** pôr `EVA_PATIENT_MOBILE_AUTH_ENABLED=false` no `runtime.env` e recarregar o site. O app passa a mostrar "ainda não liberado". Nenhum dado se perde.
- **Versão ruim do app:** subir `EVA_PATIENT_MOBILE_MIN_VERSION` para forçar a atualização.
- **Paciente preso:** a sessão do app é separada da do portal web; entrar de novo com CPF + código resolve. Conta travada por PIN volta com o código do WhatsApp.
