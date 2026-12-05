# Registro de autorização do canário Aiqfome

Preencher no sistema corporativo aprovado e guardar o identificador no cofre
documental. Não registrar segredos ou tokens neste formulário. Este template
não é, por si só, uma autorização concedida pelo cliente.

| Campo                                          | Registro aprovado                                                                                                                 |
| ---------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| Cliente / fornecedor                           |                                                                                                                                   |
| Referência do contrato ou autorização no cofre |                                                                                                                                   |
| Responsável interno e aprovador                |                                                                                                                                   |
| Data/hora e evidência da autorização           |                                                                                                                                   |
| Finalidade autorizada                          |                                                                                                                                   |
| Origem e URL avaliada                          | `https://aiqfome.com/cidades` e páginas públicas canônicas de cidade/estabelecimento                                              |
| Campos permitidos                              | Identificador, cidade/UF, URL pública, situação pública, horário e hash do HTML observado                                         |
| Campos proibidos                               | Credenciais, conteúdo autenticado, dados de consumidores, contatos importados, leads/CRM e conteúdo bruto de página enviado à EVA |
| Cadência/janela                                | No máximo uma execução manual de canário em `00:00–06:00 America/Sao_Paulo`; timer só após revisão                                |
| Limite cumulativo                              | Até 2 cidades e 20 estabelecimentos por cidade                                                                                    |
| Retenção aprovada                              |                                                                                                                                   |
| Plano de backup e responsável pelo host        |                                                                                                                                   |
| Data de expiração/revisão                      |                                                                                                                                   |
| Critérios de parada                            | 401/403, 429 persistente, aumento fora dos limites, conteúdo fora do escopo, divergência de recibo ou pedido do cliente           |
| SHA integral aprovado                          |                                                                                                                                   |
| Motivo registrado no workflow de produção      |                                                                                                                                   |

## Aceite operacional

- [ ] A fonte continua sendo conteúdo público e o cliente autorizou esse uso.
- [ ] A aprovação cobre finalidade, campos, cadência, limites e retenção acima.
- [ ] A Function de ingestão está limitada ao segredo compartilhado do backend.
- [ ] O host está preparado com timer desabilitado e service parado.
- [ ] O primeiro disparo será manual e revisado antes de habilitar recorrência.
- [ ] O escopo não é ingestão de leads, contatos ou consumidores.
