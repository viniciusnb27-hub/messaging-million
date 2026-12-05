/*
 * Configuração do site público da Celomar Automóveis.
 *
 * É o ÚNICO arquivo que precisa ser editado para trocar contato, endereço e
 * endereços dos serviços. Tudo aqui é público (vai para o navegador): nunca
 * coloque senha, chave secreta ou token neste arquivo.
 *
 * Campos com "A DEFINIR" (ou vazios) não aparecem no site: no lugar do número
 * o visitante vê apenas o botão "Fale conosco".
 *
 * Depois de editar, suba só este arquivo para a hospedagem (cache de 5 minutos).
 */
window.CELOMAR_SITE = {
  brandName: "Celomar Automóveis",
  siteUrl: "https://celomarautomoveis.com",

  // Vitrine (Edge Function pública gestor-public-showcase do Supabase).
  // Projeto Supabase da EVA (schema gestor), o mesmo de todos os clientes.
  showcaseUrl: "https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/gestor-public-showcase",
  tenantSlug: "celomar-patrimonio",

  // Plataforma de gestão (EVA Flow).
  paymentUrl: "https://gestao.celomarautomoveis.com/segunda-via",
  dealerLoginUrl: "https://gestao.celomarautomoveis.com/login",

  contact: {
    // Só dígitos, com DDI e DDD. Ex.: "5511987654321".
    whatsapp: "A DEFINIR",
    whatsappMessage: "Olá! Vim pelo site da Celomar Automóveis e quero mais informações.",
    // Como o telefone aparece no site. Ex.: "(11) 98765-4321".
    phoneDisplay: "A DEFINIR",
    email: "A DEFINIR",
    instagram: "",
    // Ex.: "Segunda a sexta, 8h às 18h; sábado, 8h às 12h".
    openingHours: "A DEFINIR",
  },

  address: {
    // Ex.: "Av. Exemplo, 1000 — Centro".
    street: "A DEFINIR",
    city: "A DEFINIR",
    state: "A DEFINIR",
    postalCode: "A DEFINIR",
    // Link do Google Maps (opcional).
    mapsUrl: "",
  },
};
