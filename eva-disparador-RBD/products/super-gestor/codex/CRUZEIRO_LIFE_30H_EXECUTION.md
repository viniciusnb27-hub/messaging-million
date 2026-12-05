# Cruzeiro Life — plano autônomo de execução (30 horas)

## Regra da janela

Executar somente trabalho local, testável e reversível. O integrador registra
evidências a cada ciclo; uma frente bloqueada por acesso, credencial,
documentação, decisão jurídica ou provider é marcada e a próxima frente começa
imediatamente.

Não fazer deploy, não alterar EVA, não aplicar banco remoto e manter Paglog,
assinatura e MobiMedical em `FAKE` ou `SANDBOX`.

## Ciclos

| Janela | Frente                    | Resultado verificável                                                             | Se bloquear                                                                  |
| ------ | ------------------------- | --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| 0–2h   | Preflight e base          | Estado do repositório, dependências, suites e backlog priorizado                  | Registrar evidência e seguir para interface/testes locais                    |
| 2–7h   | Cadastro e Customer 360   | Origem, vendedor, estados independentes e persistência tenant-scoped              | Preservar contrato de tela e criar testes estáticos                          |
| 7–11h  | Gestão de vendedores      | CRUD, acesso temporário, equipe, supervisor e carteira auditável                  | Deixar UI bloqueada de forma explícita e testar permissões existentes        |
| 11–15h | Contratos internos        | Rascunho, revisão, versão, aprovação interna e PDF de conferência                 | Concluir fluxos fake e testes de estado                                      |
| 15–18h | Benefícios e telemedicina | Elegibilidade, requisitos, consentimento e fila operacional fake                  | Registrar contrato futuro EVA/MobiMedical e testar falhas                    |
| 18–22h | Segurança e banco local   | Migrations forward-only, tipos, RLS positivo/negativo e isolamento                | Executar verificações estáticas e documentar pré-requisito de Supabase local |
| 22–25h | E2E e acessibilidade      | Cadastro, Customer 360, vendedor, contrato, telemedicina e portal fake            | Isolar falha, corrigir ou registrar teste bloqueado                          |
| 25–27h | Recuperação e operação    | Scripts/checklists de backup, restauração, diagnóstico e rollback local           | Documentar bloqueio de infraestrutura sem simular recibo                     |
| 27–30h | Integração e pacote       | `pnpm verify`, relatório de evidências, commits testados e lista externa objetiva | Não publicar nem declarar produção                                           |

## Prioridade de aceite

1. Nenhuma rota ou ação principal pode aparentar sucesso se não persistir.
2. `customerOrigin` não muda com vendedor ou comissão.
3. Toda leitura e escrita de domínio exige `organization_id` e respeita RLS.
4. Nenhum dado clínico, pagamento, Pix, boleto, assinatura ou provider real é
   ativado.
5. Dados artificiais continuam visíveis como demonstração até os gates de
   homologação real serem comprovados.

## Gates fora desta janela

- VPS, DNS, TLS e deploy final;
- Paglog, assinatura e MobiMedical reais;
- textos jurídicos e regras comerciais finais;
- qualquer planilha ou cadastro real de cliente.
