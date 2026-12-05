# Plano de Integracao

1. Criar flag server-side e layout protegido de `/app/gaming`.
2. Inserir a entrada Gaming no shell MobiMedical, sem criar login, backend ou navegacao paralela.
3. Publicar hub, mapa de distritos e rotas de modos usando as convencoes do App Router.
4. Persistir missoes, sessoes, eventos idempotentes e progresso por vendedor no Postgres existente.
5. Entregar a missao Restaurante Sabor & Brasa com cena PlayCanvas lazy e Modo Essencial equivalente.
6. Exibir debriefing, competencias e recomendacoes para modulos Academy existentes.
7. Validar regras de dominio, APIs autenticadas, fluxo E2E e responsividade.

## Flag

- Desenvolvimento: habilitada por padrao.
- Producao: desabilitada por padrao; `MOBIMEDICAL_GAMING_ENABLED=true` libera o piloto.
- Piloto: `MOBIMEDICAL_GAMING_PILOT_USER_IDS` aceita IDs centrais separados por virgula.
- Root admin continua com acesso para auditoria quando a flag global estiver desligada.
