-- Juliana atua na MobiMedical em duas frentes: venda individual e supervisÃ£o.
-- A escolha de visÃ£o Ã© apenas de apresentaÃ§Ã£o; o ERP continua sendo a fonte
-- dos valores e recebe a atuaÃ§Ã£o selecionada de forma explÃ­cita.
INSERT INTO public.user_roles (user_id, role)
VALUES ('7d79bcab-ac10-4fbb-aa0c-e4e2f785fffd', 'seller')
ON CONFLICT (user_id, role) DO NOTHING;
