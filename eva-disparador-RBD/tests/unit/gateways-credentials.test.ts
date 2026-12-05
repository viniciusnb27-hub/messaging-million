import { describe, expect, it } from "vitest";
import {
  accountRefLabel,
  buildCompositeCredential,
  compositeGateway,
  validateCompositeCredential,
} from "@/lib/eva/gateways";

const pem = (kind: string) =>
  `-----BEGIN ${kind}-----\nMIIBVgIBADANBgkqhkiG9w0BAQEFAASC\nAT8wggE7AgEAAkEA\n-----END ${kind}-----\n`;

describe("credencial composta de Stark e C6", () => {
  const stark = { accessId: "project/5656565656565656", privateKey: pem("EC PRIVATE KEY") };
  const c6 = {
    clientId: "cid-1234",
    clientSecret: "segredo-do-cliente",
    certificate: pem("CERTIFICATE"),
    privateKey: pem("PRIVATE KEY"),
  };

  it("monta JSON compacto sem espaço e com o identificador por último", () => {
    for (const [code, values] of [
      ["stark", stark],
      ["c6", c6],
    ] as const) {
      const built = buildCompositeCredential(code, values);
      expect(built).not.toMatch(/\s/);
      const parsed = JSON.parse(built) as Record<string, string>;
      expect(Object.keys(parsed).at(-1)).toBe(code === "stark" ? "accessId" : "clientId");
      expect(parsed.privateKey).toContain("-----BEGIN");
      expect(parsed.privateKey).toContain("\n");
    }
  });

  it("grava o segredo da Stark nos campos que o adaptador lê", () => {
    const parsed = JSON.parse(buildCompositeCredential("stark", stark)) as Record<string, string>;
    expect(Object.keys(parsed)).toEqual(["privateKey", "accessId"]);
    expect(parsed.accessId).toBe(stark.accessId);
  });

  it("grava o segredo do C6 nos campos que o adaptador lê, com os secretos antes", () => {
    const parsed = JSON.parse(buildCompositeCredential("c6", c6)) as Record<string, string>;
    expect(Object.keys(parsed)).toEqual(["clientSecret", "certificate", "privateKey", "clientId"]);
  });

  it("recusa ID de acesso e chave que o adaptador da Stark não aceitaria", () => {
    for (const accessId of ["5656565656565656", "project/abc", "workspace/1"]) {
      const problem = validateCompositeCredential("stark", { ...stark, accessId });
      expect(problem).toMatch(/project\/<id>/);
      expect(problem).not.toContain(accessId);
    }
    expect(
      validateCompositeCredential("stark", {
        ...stark,
        accessId: "organization/1/workspace/2",
      }),
    ).toBeNull();
    expect(
      validateCompositeCredential("stark", { ...stark, privateKey: pem("PRIVATE KEY") }),
    ).toMatch(/PEM/);
  });

  it("na Stark a tela pede o workspace como conta", () => {
    expect(accountRefLabel("stark")).toBe("ID do workspace na Stark");
    expect(accountRefLabel("c6")).toBe("Identificador da conta no provedor");
  });

  it("valida os campos sem repetir o valor na mensagem", () => {
    expect(validateCompositeCredential("stark", stark)).toBeNull();
    expect(validateCompositeCredential("c6", c6)).toBeNull();
    const bad = validateCompositeCredential("stark", { ...stark, privateKey: "segredo-solto" });
    expect(bad).toMatch(/PEM/);
    expect(bad).not.toContain("segredo-solto");
    expect(validateCompositeCredential("c6", { ...c6, clientId: "com espaço" })).toMatch(/espaços/);
    expect(validateCompositeCredential("c6", { ...c6, certificate: pem("PRIVATE KEY") })).toMatch(
      /PEM/,
    );
    expect(validateCompositeCredential("stark", { ...stark, privateKey: "" })).toMatch(/PEM/);
    expect(validateCompositeCredential("asaas", stark)).toMatch(/sem credencial/);
  });

  it("só Stark e C6 têm credencial composta", () => {
    expect(compositeGateway("stark")?.fields).toHaveLength(2);
    expect(compositeGateway("c6")?.fields).toHaveLength(4);
    expect(compositeGateway("asaas")).toBeNull();
    expect(compositeGateway("paglog")).toBeNull();
  });
});
