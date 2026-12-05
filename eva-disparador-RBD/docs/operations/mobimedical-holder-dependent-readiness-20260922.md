# Readiness de dependentes gerenciados pelo titular

## Divergência comprovada

Após a publicação `721af21f10f2e1d1b1c6416ab69e810ebf507980`, o titular
autenticado visualizou um benefício e três dependentes. Selecionar um dependente
retornou estado de acesso em preparação e removeu o seletor da tela.

A definição remota de `eva_clinic_patient_readiness` ainda calculava
`authLinked` contra o beneficiário selecionado e o usuário do titular. Também
negava dependentes a titulares sem vínculo administrativo com a empresa.
Isso divergia da autoridade do snapshot e do requisito aprovado de gestão pelo
titular sem telefone ou Auth próprio do dependente.

## Correção delimitada

A migration forward `20260922182936` separa o cliente do ator do beneficiário.
Usa as mesmas autoridades de self exato/relação ativa e entitlement do snapshot.
O vínculo Auth é sempre o do ator; verificação clínica, benefício, sessão e
consumo continuam vinculados ao beneficiário. Dependente com acesso próprio
continua impedido de consultar titular ou irmãos. Membership administrativo
nunca substitui o vínculo clínico para `authLinked`.

A tela permite voltar ao titular mesmo sem snapshot do dependente. O retorno
limpa seleção de consulta e mutations e revalida o contexto; não reutiliza
escopo do dependente nem libera atendimento por inferência do navegador.

## Aceitação e limites

pgTAP sintético: titular sem membership → dependente sem Auth; dependente próprio;
negação entre empresas/famílias, relação suspensa/expirada e dependente→titular/irmão;
staff sem vínculo clínico permanece em AUTH_LINK_REQUIRED. Testes de tela cobrem
retorno ao titular, revalidação e falha sem reapresentar dados antigos.

Este registro descreve candidato, não aprovação de pgTAP nem recibo de deploy.
Executar certificação isolada, aplicar somente o forward pendente e publicar
o frontend no SHA final aprovado. Não modificar dados reais de beneficiários
para fabricar elegibilidade. A identidade clínica de cada dependente ainda
precisa estar válida no fornecedor antes de iniciar atendimento.
