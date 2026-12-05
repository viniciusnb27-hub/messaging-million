# Modelo de Dados

- `game_missions`: catálogo versionado; somente uma versão publicada por missão.
- `game_sessions`: tentativa vinculada à versão, dificuldade, checkpoint e avaliação final.
- `game_session_events`: sequência e chave de idempotência por sessão.
- `seller_game_mission_progress`: melhor score e competências por missão e vendedor.
- `game_profiles`: XP total, modo preferido, qualidade e participação opt-in na Liga.
- `game_practice_attempts`: respostas de Plantão, Arena e Laboratório avaliadas no servidor.
- `game_achievements` e `seller_game_achievements`: marcos profissionais conquistados.
- `game_analytics_events`: telemetria categórica sem fala livre ou dado clínico real.

As tabelas usam FK para `sellers`, `timestamptz`, checks de domínio e índices derivados das consultas. Eventos são idempotentes e numerados em sequência. O navegador nunca envia score ou XP confiável.

A migration de fechamento é `20260711110000_complete_mobimedical_gaming.sql`. Ela é aditiva e preserva sessões e progresso existentes.
