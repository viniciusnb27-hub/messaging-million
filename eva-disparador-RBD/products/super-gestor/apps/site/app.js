/* Celomar Automóveis — comportamento do site (JavaScript puro, sem dependências). */
(function () {
  "use strict";

  var cfg = window.CELOMAR_SITE || {};
  var contact = cfg.contact || {};
  var address = cfg.address || {};
  var PLACEHOLDER = "/assets/car-placeholder.svg";
  var REQUEST_TIMEOUT_MS = 12000;

  // Campo "A DEFINIR" (ou vazio) conta como não configurado e não aparece.
  function isDefined(value) {
    return typeof value === "string" && value.trim() !== "" && !/a[\s_-]*definir/i.test(value);
  }

  function safeHttpsUrl(value) {
    if (!isDefined(value)) return null;
    try {
      var url = new URL(value);
      return url.protocol === "https:" ? url.href : null;
    } catch (_error) {
      return null;
    }
  }

  // HTTPS em produção; http://localhost só para testes locais.
  function fetchableUrl(value) {
    var secure = safeHttpsUrl(value);
    if (secure) return secure;
    if (typeof value === "string" && /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?\//.test(value)) {
      return value;
    }
    return null;
  }

  function whatsappDigits() {
    if (!isDefined(contact.whatsapp)) return null;
    var digits = contact.whatsapp.replace(/\D/g, "");
    return digits.length >= 12 && digits.length <= 13 ? digits : null;
  }

  function whatsappLink(message) {
    var digits = whatsappDigits();
    if (!digits) return null;
    return "https://wa.me/" + digits + "?text=" + encodeURIComponent(message);
  }

  function formatWhatsapp(digits) {
    // 55 + DDD + número (8 ou 9 dígitos).
    var local = digits.slice(2);
    var ddd = local.slice(0, 2);
    var number = local.slice(2);
    var split = number.length - 4;
    return "(" + ddd + ") " + number.slice(0, split) + "-" + number.slice(split);
  }

  var money = new Intl.NumberFormat("pt-BR", {
    style: "currency",
    currency: "BRL",
    minimumFractionDigits: 0,
    maximumFractionDigits: 0,
  });
  var integer = new Intl.NumberFormat("pt-BR");

  // Links da plataforma ------------------------------------------------------
  function applyPlatformLinks() {
    var payment = safeHttpsUrl(cfg.paymentUrl);
    var dealer = safeHttpsUrl(cfg.dealerLoginUrl);
    document.querySelectorAll('[data-link="payment"]').forEach(function (link) {
      if (payment) link.href = payment;
    });
    document.querySelectorAll('[data-link="dealer"]').forEach(function (link) {
      if (dealer) link.href = dealer;
    });
  }

  // Chamadas de contato ---------------------------------------------------------
  var TOPIC_MESSAGES = {
    parcelamento: "Olá! Quero simular a compra de um carro com parcelamento próprio.",
    aluguel: "Olá! Quero alugar um carro para rodar na Uber e na 99.",
  };

  function pointToWhatsapp(link, message) {
    var href = whatsappLink(message);
    if (!href) return;
    link.href = href;
    link.target = "_blank";
    link.rel = "noopener";
  }

  function applyContactCtas() {
    var base = isDefined(contact.whatsappMessage)
      ? contact.whatsappMessage
      : "Olá! Vim pelo site da Celomar Automóveis.";
    document.querySelectorAll("[data-contact-cta]").forEach(function (link) {
      pointToWhatsapp(link, TOPIC_MESSAGES[link.getAttribute("data-topic")] || base);
    });
    var button = document.getElementById("botao-whatsapp");
    if (button && whatsappDigits()) {
      pointToWhatsapp(button, base);
      button.hidden = false;
    }
  }

  function addContactItem(list, label, text, href) {
    var item = document.createElement("div");
    var dt = document.createElement("dt");
    var dd = document.createElement("dd");
    dt.textContent = label;
    if (href) {
      var link = document.createElement("a");
      link.href = href;
      link.textContent = text;
      if (/^https:/.test(href)) {
        link.target = "_blank";
        link.rel = "noopener";
      }
      dd.appendChild(link);
    } else {
      dd.textContent = text;
    }
    item.appendChild(dt);
    item.appendChild(dd);
    list.appendChild(item);
  }

  function addressLines() {
    var lines = [];
    if (isDefined(address.street)) lines.push(address.street.trim());
    var cityState = [address.city, address.state].filter(isDefined).join(" — ");
    if (cityState) lines.push(cityState);
    if (isDefined(address.postalCode)) lines.push("CEP " + address.postalCode.trim());
    return lines;
  }

  function renderContactList() {
    var list = document.getElementById("contato-lista");
    if (!list) return;
    var before = list.children.length;
    var digits = whatsappDigits();
    if (digits) {
      addContactItem(
        list,
        "WhatsApp",
        formatWhatsapp(digits),
        whatsappLink(contact.whatsappMessage || ""),
      );
    }
    if (isDefined(contact.phoneDisplay)) {
      var tel = contact.phoneDisplay.replace(/[^\d+]/g, "");
      addContactItem(list, "Telefone", contact.phoneDisplay.trim(), tel ? "tel:" + tel : null);
    }
    if (isDefined(contact.email) && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(contact.email.trim())) {
      addContactItem(list, "E-mail", contact.email.trim(), "mailto:" + contact.email.trim());
    }
    var lines = addressLines();
    if (lines.length) {
      addContactItem(list, "Endereço", lines.join(", "), safeHttpsUrl(address.mapsUrl));
    }
    if (isDefined(contact.openingHours)) {
      addContactItem(list, "Horário", contact.openingHours.trim(), null);
    }
    var instagram = safeHttpsUrl(contact.instagram);
    if (instagram)
      addContactItem(list, "Instagram", instagram.replace(/^https:\/\/(www\.)?/, ""), instagram);

    var soon = document.getElementById("contato-em-breve");
    if (soon && list.children.length > before) soon.remove();
  }

  // Dados estruturados com o contato configurado (schema.org AutoDealer).
  function enrichSchema() {
    var node = document.getElementById("schema-org");
    if (!node) return;
    try {
      var data = JSON.parse(node.textContent);
      var digits = whatsappDigits();
      if (isDefined(contact.phoneDisplay)) data.telephone = contact.phoneDisplay.trim();
      else if (digits) data.telephone = "+" + digits;
      if (isDefined(contact.email)) data.email = contact.email.trim();
      if (isDefined(address.street) || isDefined(address.city)) {
        data.address = { "@type": "PostalAddress", addressCountry: "BR" };
        if (isDefined(address.street)) data.address.streetAddress = address.street.trim();
        if (isDefined(address.city)) data.address.addressLocality = address.city.trim();
        if (isDefined(address.state)) data.address.addressRegion = address.state.trim();
        if (isDefined(address.postalCode)) data.address.postalCode = address.postalCode.trim();
      }
      var instagram = safeHttpsUrl(contact.instagram);
      if (instagram) data.sameAs = [instagram];
      node.textContent = JSON.stringify(data);
    } catch (_error) {
      /* mantém o bloco original */
    }
  }

  // Menu ---------------------------------------------------------------------------
  function setupMenu() {
    var toggle = document.querySelector(".menu-toggle");
    var nav = document.getElementById("menu-principal");
    if (!toggle || !nav) return;
    function setOpen(open) {
      nav.classList.toggle("is-open", open);
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
      toggle.setAttribute("aria-label", open ? "Fechar menu" : "Abrir menu");
    }
    toggle.addEventListener("click", function () {
      setOpen(!nav.classList.contains("is-open"));
    });
    nav.addEventListener("click", function (event) {
      if (event.target.closest("a")) setOpen(false);
    });
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && nav.classList.contains("is-open")) {
        setOpen(false);
        toggle.focus();
      }
    });
  }

  // Vitrine ------------------------------------------------------------------------
  var state = { vehicles: [] };
  var grid = document.getElementById("vitrine");
  var filters = document.getElementById("filtros");
  var brandSelect = document.getElementById("filtro-marca");
  var priceSelect = document.getElementById("filtro-preco");
  var countLine = document.getElementById("contagem");
  var emptyState = document.getElementById("vitrine-vazia");
  var noMatchState = document.getElementById("vitrine-sem-filtro");
  var errorState = document.getElementById("vitrine-erro");
  var template = document.getElementById("card-template");

  function show(element, visible) {
    if (element) element.hidden = !visible;
  }

  function showSkeleton() {
    grid.textContent = "";
    for (var i = 0; i < 3; i += 1) {
      var sk = document.createElement("div");
      sk.className = "card skeleton";
      sk.setAttribute("aria-hidden", "true");
      grid.appendChild(sk);
    }
    grid.setAttribute("aria-busy", "true");
    countLine.textContent = "Carregando carros disponíveis…";
    show(emptyState, false);
    show(noMatchState, false);
    show(errorState, false);
  }

  function yearLabel(vehicle) {
    if (!vehicle.manufactureYear) return String(vehicle.modelYear || "");
    if (!vehicle.modelYear || vehicle.manufactureYear === vehicle.modelYear) {
      return String(vehicle.manufactureYear);
    }
    return vehicle.manufactureYear + "/" + vehicle.modelYear;
  }

  function normalizeVehicle(raw) {
    if (!raw || typeof raw !== "object") return null;
    var price = Number(raw.priceCents);
    var title = typeof raw.title === "string" ? raw.title.trim() : "";
    if (!title || !Number.isFinite(price) || price <= 0) return null;
    return {
      id: String(raw.id || ""),
      title: title,
      make: typeof raw.make === "string" ? raw.make.trim() : "",
      manufactureYear: Number(raw.manufactureYear) || null,
      modelYear: Number(raw.modelYear) || null,
      fuel: typeof raw.fuel === "string" ? raw.fuel.trim() : "",
      mileageKm: Number.isFinite(Number(raw.mileageKm)) ? Number(raw.mileageKm) : null,
      priceCents: price,
      photoUrl: fetchableUrl(raw.photoUrl),
    };
  }

  function renderCard(vehicle) {
    var node = template.content.firstElementChild.cloneNode(true);
    var img = node.querySelector("img");
    img.src = vehicle.photoUrl || PLACEHOLDER;
    img.alt = vehicle.photoUrl ? vehicle.title + ", " + yearLabel(vehicle) : "";
    img.addEventListener("error", function onError() {
      img.removeEventListener("error", onError);
      img.src = PLACEHOLDER;
      img.alt = "";
    });
    node.querySelector(".vehicle-title").textContent = vehicle.title;
    var meta = [yearLabel(vehicle)];
    if (vehicle.mileageKm !== null) meta.push(integer.format(vehicle.mileageKm) + " km");
    if (vehicle.fuel) meta.push(vehicle.fuel);
    node.querySelector(".vehicle-meta").textContent = meta.filter(Boolean).join(" · ");
    var price = node.querySelector(".vehicle-price");
    price.textContent = money.format(vehicle.priceCents / 100);
    var note = document.createElement("small");
    note.textContent = "Parcelamento próprio, sem banco";
    price.appendChild(note);
    var cta = node.querySelector(".vehicle-cta");
    cta.setAttribute(
      "aria-label",
      "Tenho interesse no " + vehicle.title + " " + yearLabel(vehicle),
    );
    pointToWhatsapp(
      cta,
      "Olá! Tenho interesse no " +
        vehicle.title +
        " " +
        yearLabel(vehicle) +
        ", anunciado por " +
        money.format(vehicle.priceCents / 100) +
        " no site.",
    );
    return node;
  }

  function priceRange() {
    var value = priceSelect.value;
    if (!value) return null;
    var parts = value.split("-");
    return {
      min: parts[0] ? Number(parts[0]) * 100 : 0,
      max: parts[1] ? Number(parts[1]) * 100 : Infinity,
    };
  }

  function render() {
    var brand = brandSelect.value;
    var range = priceRange();
    var list = state.vehicles.filter(function (vehicle) {
      if (brand && vehicle.make !== brand) return false;
      if (range && (vehicle.priceCents < range.min || vehicle.priceCents > range.max)) return false;
      return true;
    });
    grid.textContent = "";
    grid.setAttribute("aria-busy", "false");
    var fragment = document.createDocumentFragment();
    list.forEach(function (vehicle) {
      fragment.appendChild(renderCard(vehicle));
    });
    grid.appendChild(fragment);
    var total = state.vehicles.length;
    if (list.length === total) {
      countLine.textContent = total === 1 ? "1 carro disponível" : total + " carros disponíveis";
    } else {
      countLine.textContent = list.length + " de " + total + " carros";
    }
    show(noMatchState, list.length === 0);
  }

  function fillBrands() {
    var brands = Array.from(
      new Set(
        state.vehicles
          .map(function (v) {
            return v.make;
          })
          .filter(Boolean),
      ),
    ).sort(function (a, b) {
      return a.localeCompare(b, "pt-BR");
    });
    brandSelect.length = 1;
    brands.forEach(function (brand) {
      var option = document.createElement("option");
      option.value = brand;
      option.textContent = brand;
      brandSelect.appendChild(option);
    });
  }

  function showEmpty() {
    grid.textContent = "";
    grid.setAttribute("aria-busy", "false");
    countLine.textContent = "";
    show(filters, false);
    show(emptyState, true);
  }

  function showError() {
    grid.textContent = "";
    grid.setAttribute("aria-busy", "false");
    countLine.textContent = "";
    show(filters, false);
    show(errorState, true);
  }

  function loadShowcase() {
    if (!grid || !template) return;
    var base = fetchableUrl(cfg.showcaseUrl);
    if (!base || !isDefined(cfg.tenantSlug)) {
      showEmpty();
      return;
    }
    showSkeleton();
    var url = new URL(base);
    url.searchParams.set("tenant", cfg.tenantSlug.trim());
    var controller = "AbortController" in window ? new AbortController() : null;
    var timer = setTimeout(function () {
      if (controller) controller.abort();
    }, REQUEST_TIMEOUT_MS);
    fetch(url.href, {
      method: "GET",
      headers: { accept: "application/json" },
      credentials: "omit",
      signal: controller ? controller.signal : undefined,
    })
      .then(function (response) {
        if (!response.ok) throw new Error("HTTP " + response.status);
        return response.json();
      })
      .then(function (body) {
        clearTimeout(timer);
        var raw = body && Array.isArray(body.vehicles) ? body.vehicles : null;
        if (!raw) throw new Error("Resposta inválida");
        state.vehicles = raw.map(normalizeVehicle).filter(Boolean);
        if (!state.vehicles.length) {
          showEmpty();
          return;
        }
        fillBrands();
        show(filters, true);
        render();
      })
      .catch(function () {
        clearTimeout(timer);
        showError();
      });
  }

  function setupFilters() {
    if (!filters) return;
    brandSelect.addEventListener("change", render);
    priceSelect.addEventListener("change", render);
    filters.addEventListener("reset", function () {
      setTimeout(render, 0);
    });
    filters.addEventListener("submit", function (event) {
      event.preventDefault();
    });
    var clear = document.getElementById("limpar-filtros");
    if (clear) {
      clear.addEventListener("click", function () {
        filters.reset();
      });
    }
    var retry = document.getElementById("tentar-novamente");
    if (retry) retry.addEventListener("click", loadShowcase);
  }

  // Início -------------------------------------------------------------------------
  var year = document.getElementById("ano");
  if (year) year.textContent = String(new Date().getFullYear());
  applyPlatformLinks();
  applyContactCtas();
  renderContactList();
  enrichSchema();
  setupMenu();
  setupFilters();
  loadShowcase();
})();
