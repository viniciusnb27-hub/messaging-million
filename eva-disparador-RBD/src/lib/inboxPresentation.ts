const EVA_TIME_ZONE = "America/Sao_Paulo";

type DatedMessage = {
  created_at: string;
};

type CalendarParts = {
  day: string;
  month: string;
  year: string;
};

export type MessageDayGroup<T extends DatedMessage> = {
  key: string;
  label: string;
  messages: T[];
};

const calendarPartsFormatter = new Intl.DateTimeFormat("en-CA", {
  timeZone: EVA_TIME_ZONE,
  day: "2-digit",
  month: "2-digit",
  year: "numeric",
});

const messageTimeFormatter = new Intl.DateTimeFormat("pt-BR", {
  timeZone: EVA_TIME_ZONE,
  hour: "2-digit",
  minute: "2-digit",
  hourCycle: "h23",
});

const messageDayFormatter = new Intl.DateTimeFormat("pt-BR", {
  timeZone: EVA_TIME_ZONE,
  weekday: "long",
  day: "numeric",
  month: "long",
});

const parseDate = (value: string | null | undefined) => {
  if (!value) return null;

  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
};

function getCalendarParts(date: Date): CalendarParts {
  const parts = calendarPartsFormatter.formatToParts(date);
  const readPart = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find((part) => part.type === type)?.value ?? "";

  return {
    day: readPart("day"),
    month: readPart("month"),
    year: readPart("year"),
  };
}

function getCalendarKey(date: Date) {
  const { day, month, year } = getCalendarParts(date);
  return `${year}-${month}-${day}`;
}

export function formatMessageTime(createdAt: string | null | undefined) {
  const date = parseDate(createdAt);
  return date ? messageTimeFormatter.format(date) : "";
}

export function formatConversationTimestamp(
  lastMessageAt: string | null | undefined,
  now = new Date(),
) {
  const date = parseDate(lastMessageAt);
  if (!date) return "";

  const calendarDate = getCalendarParts(date);
  const currentDate = getCalendarParts(now);
  if (getCalendarKey(date) === getCalendarKey(now)) return formatMessageTime(lastMessageAt);

  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (getCalendarKey(date) === getCalendarKey(yesterday)) return "Ontem";

  const formattedDay = `${calendarDate.day}/${calendarDate.month}`;
  return calendarDate.year === currentDate.year
    ? formattedDay
    : `${formattedDay}/${calendarDate.year.slice(-2)}`;
}

export function formatMessageDay(createdAt: string, now = new Date()) {
  const date = parseDate(createdAt);
  if (!date) return "Data indisponível";
  if (getCalendarKey(date) === getCalendarKey(now)) return "Hoje";

  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (getCalendarKey(date) === getCalendarKey(yesterday)) return "Ontem";

  const label = messageDayFormatter.format(date);
  return label.charAt(0).toUpperCase() + label.slice(1);
}

export function groupMessagesByDay<T extends DatedMessage>(messages: T[], now = new Date()) {
  return messages.reduce<MessageDayGroup<T>[]>((groups, message) => {
    const date = parseDate(message.created_at);
    const key = date ? getCalendarKey(date) : `invalid-${groups.length}`;
    const lastGroup = groups.at(-1);

    if (lastGroup?.key === key) {
      lastGroup.messages.push(message);
      return groups;
    }

    groups.push({ key, label: formatMessageDay(message.created_at, now), messages: [message] });
    return groups;
  }, []);
}

// Conversa por cliente: a mesma conversa pode passar por vários chips da empresa. Cada
// mensagem guarda o chip por onde passou (messages.source_device_id).
type ChipDevice = { id: string; name: string | null; phone_number?: string | null };

/** "(41) 99999-0000" para 5541999990000; outros formatos voltam só com os dígitos. */
export function formatChipPhone(raw: string | null | undefined) {
  const digits = (raw ?? "").replace(/\D/g, "");
  const national = digits.length >= 12 && digits.startsWith("55") ? digits.slice(2) : digits;
  if (national.length === 11) {
    return `(${national.slice(0, 2)}) ${national.slice(2, 7)}-${national.slice(7)}`;
  }
  if (national.length === 10) {
    return `(${national.slice(0, 2)}) ${national.slice(2, 6)}-${national.slice(6)}`;
  }
  return digits;
}

/** Rótulo do chip de uma mensagem: "Chip 01 · (41) 99999-0000". */
export function describeMessageChip(device: ChipDevice | null | undefined) {
  if (!device) return "Chip não identificado";
  const phone = formatChipPhone(device.phone_number);
  const name = (device.name ?? "").trim();
  if (name && phone) return `${name} · ${phone}`;
  return name || phone || "Chip não identificado";
}

/** Só mostra o chip em cada mensagem quando a conversa passou por mais de um chip. */
export function threadUsesSeveralChips(messages: Array<{ source_device_id?: string | null }>) {
  const chips = new Set<string>();
  for (const message of messages) {
    if (message.source_device_id) chips.add(message.source_device_id);
    if (chips.size > 1) return true;
  }
  return false;
}
