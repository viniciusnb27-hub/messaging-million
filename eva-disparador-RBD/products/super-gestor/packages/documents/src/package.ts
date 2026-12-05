import type { ContractPackageData, RenderedDocument } from "./types.js";
import { renderDocument } from "./render.js";

export interface ContractTemplates {
  summary: string;
  funeral?: string;
  telemedicine?: string;
  privacy: string;
  paymentAuthorization?: string;
}

export function createContractPackage(
  data: ContractPackageData,
  templates: ContractTemplates,
): RenderedDocument[] {
  if (data.legalTextStatus !== "APPROVED") {
    // Draft generation is allowed for review, but callers must block signing.
  }

  const documents: RenderedDocument[] = [
    renderDocument({
      code: "CONTRACT_SUMMARY",
      title: "Resumo da Contratação",
      templateVersion: data.templateVersion,
      template: templates.summary,
      data,
    }),
  ];

  if (data.products.some((item) => item.code === "FUNERAL") && templates.funeral) {
    documents.push(
      renderDocument({
        code: "FUNERAL_TERM",
        title: "Termo de Adesão ao Plano Funerário",
        templateVersion: data.templateVersion,
        template: templates.funeral,
        data,
      }),
    );
  }

  if (data.products.some((item) => item.code === "TELEMEDICINE") && templates.telemedicine) {
    documents.push(
      renderDocument({
        code: "TELEMEDICINE_TERM",
        title: "Termo de Adesão à Telemedicina",
        templateVersion: data.templateVersion,
        template: templates.telemedicine,
        data,
      }),
    );
  }

  documents.push(
    renderDocument({
      code: "PRIVACY_NOTICE",
      title: "Aviso de Privacidade",
      templateVersion: data.templateVersion,
      template: templates.privacy,
      data,
    }),
  );

  if (templates.paymentAuthorization) {
    documents.push(
      renderDocument({
        code: "PAYMENT_AUTHORIZATION",
        title: "Autorização de Cobrança",
        templateVersion: data.templateVersion,
        template: templates.paymentAuthorization,
        data,
      }),
    );
  }

  return documents;
}
