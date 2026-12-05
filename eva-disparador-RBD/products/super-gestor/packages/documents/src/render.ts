import { createHash } from "node:crypto";
import Handlebars from "handlebars";
import type { ContractPackageData, RenderedDocument } from "./types.js";

Handlebars.registerHelper("money", (value: string) => {
  const cents = BigInt(value);
  const integer = cents / 100n;
  const decimal = (cents % 100n).toString().padStart(2, "0");
  return `R$ ${integer.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".")},${decimal}`;
});

Handlebars.registerHelper("dateBr", (value?: string) => {
  if (!value) return "—";
  const date = new Date(`${value}T12:00:00Z`);
  return new Intl.DateTimeFormat("pt-BR", { timeZone: "UTC" }).format(date);
});

Handlebars.registerHelper("join", (values: unknown, separator: unknown = ", ") =>
  Array.isArray(values) ? values.map((value) => String(value)).join(String(separator)) : "",
);

export function renderDocument(input: {
  code: string;
  title: string;
  templateVersion: number;
  template: string;
  data: ContractPackageData;
}): RenderedDocument {
  const compile = Handlebars.compile(input.template, {
    strict: true,
    noEscape: false,
  });
  const html = compile(input.data);
  const sha256 = createHash("sha256").update(html).digest("hex");

  return {
    code: input.code,
    title: input.title,
    templateVersion: input.templateVersion,
    html,
    sha256,
    status: input.data.legalTextStatus,
  };
}
