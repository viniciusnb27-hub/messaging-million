import { jsPDF } from "jspdf";
import QRCode from "qrcode";
import type { RenderedDocument } from "./types.js";

function htmlToPlainText(html: string): string {
  return html
    .replace(/<style[\s\S]*?<\/style>/gi, "")
    .replace(/<script[\s\S]*?<\/script>/gi, "")
    .replace(/<\/(p|div|h1|h2|h3|li|tr)>/gi, "\n")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

export async function documentToPdf(input: {
  document: RenderedDocument;
  verificationUrl?: string;
  footer?: string;
}): Promise<Uint8Array> {
  const pdf = new jsPDF({
    unit: "mm",
    format: "a4",
    orientation: "portrait",
    compress: true,
  });
  const margin = 18;
  const width = 210 - margin * 2;
  const pageHeight = 297;
  let y = 20;

  pdf.setFont("helvetica", "bold");
  pdf.setFontSize(16);
  pdf.text(input.document.title, margin, y);
  y += 10;

  pdf.setFont("helvetica", "normal");
  pdf.setFontSize(9);
  pdf.text(
    `Versão ${input.document.templateVersion} · SHA-256 ${input.document.sha256}`,
    margin,
    y,
  );
  y += 8;

  const text = htmlToPlainText(input.document.html);
  const paragraphs = text.split("\n");
  pdf.setFontSize(10);

  for (const paragraph of paragraphs) {
    if (!paragraph.trim()) {
      y += 4;
      continue;
    }
    const lines = pdf.splitTextToSize(paragraph, width) as string[];
    const required = lines.length * 5;
    if (y + required > pageHeight - 22) {
      pdf.addPage();
      y = 20;
    }
    pdf.text(lines, margin, y);
    y += required + 2;
  }

  if (input.verificationUrl) {
    const qr = await QRCode.toDataURL(input.verificationUrl, {
      errorCorrectionLevel: "M",
      margin: 1,
      width: 256,
    });
    if (y + 38 > pageHeight - 18) {
      pdf.addPage();
      y = 20;
    }
    pdf.addImage(qr, "PNG", margin, y, 30, 30);
    pdf.setFontSize(8);
    pdf.text("Verifique a autenticidade:", margin + 36, y + 10);
    pdf.text(input.verificationUrl, margin + 36, y + 16, {
      maxWidth: width - 36,
    });
  }

  const pages = pdf.getNumberOfPages();
  for (let page = 1; page <= pages; page += 1) {
    pdf.setPage(page);
    pdf.setFontSize(8);
    pdf.text(
      input.footer ?? "Documento gerado pelo Yatta Gestor de Negócios.",
      margin,
      pageHeight - 10,
    );
    pdf.text(`${page}/${pages}`, 190, pageHeight - 10, { align: "right" });
  }

  return new Uint8Array(pdf.output("arraybuffer"));
}
