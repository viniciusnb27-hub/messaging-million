// @vitest-environment jsdom
import { useState } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { formatCpfCnpj, isValidCnpj, isValidCpf, validateIdentifier } from "./document";
import { IdentifierStep } from "./IdentifierStep";
import { buttonByText, click, inputByLabel, mount, typeInto, type Mounted } from "./test-utils";

// Documentos de teste com dígitos verificadores válidos (não pertencem a ninguém real).
const VALID_CPF = "52998224725";
const VALID_CNPJ = "11222333000181";

describe("máscara de CPF e CNPJ", () => {
  it("formata o CPF enquanto a pessoa digita", () => {
    expect(formatCpfCnpj("529")).toBe("529");
    expect(formatCpfCnpj("5299")).toBe("529.9");
    expect(formatCpfCnpj("5299822")).toBe("529.982.2");
    expect(formatCpfCnpj("5299822472")).toBe("529.982.247-2");
    expect(formatCpfCnpj(VALID_CPF)).toBe("529.982.247-25");
  });

  it("troca para a máscara de CNPJ a partir do 12º dígito e corta o excesso", () => {
    expect(formatCpfCnpj("112223330001")).toBe("11.222.333/0001");
    expect(formatCpfCnpj(VALID_CNPJ)).toBe("11.222.333/0001-81");
    expect(formatCpfCnpj(`${VALID_CNPJ}999`)).toBe("11.222.333/0001-81");
  });

  it("ignora letras e símbolos colados junto", () => {
    expect(formatCpfCnpj("CPF: 529.982.247-25")).toBe("529.982.247-25");
  });

  it("confere os dígitos verificadores", () => {
    expect(isValidCpf(VALID_CPF)).toBe(true);
    expect(isValidCpf("52998224724")).toBe(false);
    expect(isValidCpf("11111111111")).toBe(false);
    expect(isValidCnpj(VALID_CNPJ)).toBe(true);
    expect(isValidCnpj("11222333000182")).toBe(false);
    expect(isValidCnpj("00000000000000")).toBe(false);
  });

  it("explica o problema em português simples", () => {
    expect(validateIdentifier("")).toMatchObject({
      valid: false,
      message: "Digite o seu CPF ou CNPJ.",
    });
    expect(validateIdentifier("529.982")).toMatchObject({
      valid: false,
      message: expect.stringContaining("11 dígitos") as unknown,
    });
    expect(validateIdentifier("112223330001")).toMatchObject({
      valid: false,
      message: expect.stringContaining("14 dígitos") as unknown,
    });
    expect(validateIdentifier("529.982.247-24")).toMatchObject({ valid: false, kind: "CPF" });
    expect(validateIdentifier("529.982.247-25")).toEqual({
      valid: true,
      kind: "CPF",
      digits: VALID_CPF,
    });
    expect(validateIdentifier("11.222.333/0001-81")).toEqual({
      valid: true,
      kind: "CNPJ",
      digits: VALID_CNPJ,
    });
  });
});

function Harness({ onSubmit }: { onSubmit: (digits: string) => void }) {
  const [value, setValue] = useState("");
  return <IdentifierStep value={value} onChange={setValue} onSubmit={onSubmit} loading={false} />;
}

describe("IdentifierStep", () => {
  let mounted: Mounted | undefined;

  afterEach(async () => {
    await mounted?.unmount();
    mounted = undefined;
  });

  it("aplica a máscara de CPF e de CNPJ no campo", async () => {
    mounted = await mount(<Harness onSubmit={vi.fn()} />);
    const input = inputByLabel(mounted.container, "CPF ou CNPJ");
    await typeInto(input, VALID_CPF);
    expect(input.value).toBe("529.982.247-25");
    await typeInto(input, VALID_CNPJ);
    expect(input.value).toBe("11.222.333/0001-81");
  });

  it("mostra o erro ligado ao campo e não envia CPF com dígito errado", async () => {
    const onSubmit = vi.fn();
    mounted = await mount(<Harness onSubmit={onSubmit} />);
    const input = inputByLabel(mounted.container, "CPF ou CNPJ");
    await typeInto(input, "52998224724");
    await click(buttonByText(mounted.container, "Receber código"));

    expect(onSubmit).not.toHaveBeenCalled();
    expect(input.getAttribute("aria-invalid")).toBe("true");
    const alert = mounted.container.querySelector('[role="alert"]');
    expect(alert?.textContent).toBe("Este CPF não é válido. Confira os números.");
    expect(input.getAttribute("aria-describedby")).toContain(alert?.id ?? "sem-id");
  });

  it("envia só os dígitos quando o CNPJ é válido", async () => {
    const onSubmit = vi.fn();
    mounted = await mount(<Harness onSubmit={onSubmit} />);
    await typeInto(inputByLabel(mounted.container, "CPF ou CNPJ"), "11.222.333/0001-81");
    await click(buttonByText(mounted.container, "Receber código"));
    expect(onSubmit).toHaveBeenCalledWith(VALID_CNPJ);
  });
});
