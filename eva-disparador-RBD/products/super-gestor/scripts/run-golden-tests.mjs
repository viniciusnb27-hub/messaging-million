import { readFile, readdir, writeFile } from "node:fs/promises";
import path from "node:path";

const root = process.cwd();
const files = (await readdir(path.join(root, "config/golden-tests"))).filter((name) =>
  name.endsWith(".json"),
);
const results = [];
const safeInt = (value, name) => {
  if (!Number.isSafeInteger(value)) throw new Error(`${name} precisa ser inteiro seguro.`);
  return value;
};
const percent = (base, basisPoints) => Math.round((base * basisPoints) / 10000);
for (const file of files) {
  const suite = JSON.parse(await readFile(path.join(root, "config/golden-tests", file), "utf8"));
  for (const scenario of suite.scenarios ?? []) {
    const i = scenario.inputs;
    let actual = {};
    if (scenario.code.startsWith("FUNERAL") || scenario.code.startsWith("COMBO")) {
      const total = safeInt(i.lives * i.adhesionPerLifeCents, "adesão");
      const installment = safeInt(Math.floor(total / i.installments), "parcela");
      const maintenance = percent(total, i.maintenanceBasisPoints);
      const telemedicine = safeInt(i.lives * i.telemedicinePerLifeCents, "telemedicina");
      actual = {
        adhesionTotalCents: total,
        firstInstallmentCents: installment,
        maintenanceCents: maintenance,
        ...(telemedicine > 0 ? { telemedicineCents: telemedicine } : {}),
        firstCycleCents: installment + maintenance + telemedicine,
      };
    } else if (scenario.code === "VEHICLE_12_INSTALLMENTS_DEMO") {
      const financed = i.salePriceCents - i.downPaymentCents;
      actual = {
        financedPrincipalCents: financed,
        installmentCents: Math.floor(financed / i.installmentCount),
      };
    } else if (scenario.code === "PROPERTY_RENT_OVERDUE_DEMO") {
      const lateFee = percent(i.principalCents, i.lateFeeBasisPoints);
      const interest = Math.round(
        (i.principalCents * i.dailyInterestBasisPoints * i.daysLate) / 10000,
      );
      actual = {
        lateFeeCents: lateFee,
        interestCents: interest,
        updatedAmountCents: i.principalCents + lateFee + interest,
      };
    } else if (scenario.code === "VEHICLE_WEEKLY_RENT_DEMO") {
      const period = i.weeklyCents * i.weeks;
      actual = { periodCents: period, totalCents: period + i.excessMileageCents };
    } else {
      throw new Error(`Cenário sem calculador: ${scenario.code}`);
    }
    const pass = JSON.stringify(actual) === JSON.stringify(scenario.expected);
    results.push({
      tenantSlug: suite.tenantSlug,
      code: scenario.code,
      pass,
      expected: scenario.expected,
      actual,
    });
  }
}
const report = {
  ok: results.every((item) => item.pass),
  total: results.length,
  passed: results.filter((item) => item.pass).length,
  results,
  generatedAt: new Date().toISOString(),
};
await writeFile(
  path.join(root, "validation/golden-tests.json"),
  JSON.stringify(report, null, 2) + "\n",
);
console.log(JSON.stringify(report, null, 2));
if (!report.ok) process.exit(1);
